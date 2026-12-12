import AppKit
import BollardCore
import SwiftUI
import WebKit

enum SiteWidth: Int, CaseIterable {
  case full = 0
  case tablet = 768
  case phone = 390

  var label: String {
    switch self {
    case .full: "Fit Window"
    case .tablet: "Tablet · 768 pt"
    case .phone: "Phone · 390 pt"
    }
  }
  var symbol: String {
    switch self {
    case .full: "desktopcomputer"
    case .tablet: "ipad"
    case .phone: "iphone"
    }
  }
}

/// One private web view per selected site and listener generation.
@MainActor
final class SiteWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, ObservableObject {
  private(set) static var windows: [URL: SiteWindow] = [:]
  let window: NSWindow
  let web: WKWebView
  let address: URL
  let controls = SiteToolbar()
  private let server: PreviewServer
  private var observations: [NSKeyValueObservation] = []
  private var noticeTask: Task<Void, Never>?
  @Published var failure: String?
  @Published var loading = true
  @Published private(set) var replaced = false
  @Published private(set) var notice: String?
  @Published var width = SiteWidth.full {
    didSet { controls.sync() }
  }
  private(set) var location: URL
  var canGoBack: Bool { web.canGoBack }
  var canGoForward: Bool { web.canGoForward }

  static func show(_ url: URL, name: String, server: PreviewServer) {
    // Switching servers cannot hand over the previous site's in-memory browser data.
    if let current = windows[url], current.server != server || current.replaced {
      current.window.close()
    }
    let browser: SiteWindow
    if let current = windows[url] {
      browser = current
      // Selecting a project again must preserve the route, scroll and working form.
      if current.failure != nil { current.refresh() }
    } else {
      browser = SiteWindow(url, name: name, server: server)
      windows[url] = browser
      browser.home()
    }
    if !isHarness {
      browser.window.makeKeyAndOrderFront(nil)
      NSApp.activate()
    }
  }

  private init(_ url: URL, name: String, server: PreviewServer) {
    address = url
    self.server = server
    location = url
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    web = WKWebView(frame: .zero, configuration: config)
    web.allowsBackForwardNavigationGestures = true
    let bounds = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 900)
    window = BrowserWindow(
      contentRect: NSRect(
        x: 0, y: 0, width: min(1120, bounds.width * 0.88),
        height: min(820, bounds.height * 0.84)),
      styleMask: [.titled, .closable, .resizable, .miniaturizable],
      backing: .buffered, defer: false)
    super.init()
    web.navigationDelegate = self
    window.title = name + " — Bollard"
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.contentMinSize = CGSize(width: 410, height: 320)
    window.contentView = NSHostingView(rootView: BrowserView(browser: self))
    controls.install(on: self)
    window.center()
    // A single-page app changes routes without completing another WKNavigation.
    observations = [
      web.observe(\.url) { [weak self] _, _ in Task { @MainActor in self?.syncNavigation() } },
      web.observe(\.canGoBack) { [weak self] _, _ in Task { @MainActor in self?.controls.sync() } },
      web.observe(\.canGoForward) { [weak self] _, _ in Task { @MainActor in self?.controls.sync() }
      },
    ]
  }

  func windowWillClose(_ notification: Notification) {
    observations.removeAll()
    noticeTask?.cancel()
    web.stopLoading()
    web.navigationDelegate = nil
    window.contentView = nil
    window.toolbar = nil
    if Self.windows[address] === self { Self.windows[address] = nil }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    Task { _ = await verifyServer() }
  }

  private func sameOrigin(_ url: URL) -> Bool {
    url.host()?.lowercased() == address.host()?.lowercased() && url.scheme == address.scheme
      && url.port == address.port && url.user == nil && url.password == nil
  }

  private func syncNavigation() {
    if let url = web.url, sameOrigin(url), url != location { location = url }
    controls.sync()
  }

  func home() {
    guard !replaced else { return }
    failure = nil
    web.load(URLRequest(url: address))
  }

  func route(_ text: String) -> URL? {
    let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !path.isEmpty, path.utf8.count <= 4096,
      path.rangeOfCharacter(from: .controlCharacters) == nil,
      !path.hasPrefix("//"), !path.contains("\\"),
      let url = URL(string: path, relativeTo: location)?.absoluteURL, sameOrigin(url)
    else { return nil }
    return url
  }

  func go(_ input: String) {
    guard !replaced else { return }
    guard let url = route(input) else {
      notify("Enter a path or a URL on this local server.")
      return
    }
    failure = nil
    web.load(URLRequest(url: url))
  }

  func copyLocation() {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(location.absoluteString, forType: .string)
    notify("URL copied")
  }

  func saveLocation() async {
    let url = location
    guard await verifyServer(), url == location else { return }
    do {
      _ = try await Task.detached(priority: .userInitiated) {
        try PreviewShelf.record(url.absoluteString)
      }.value
      notify("Saved in Previews for 24 hours")
    } catch { notify("Couldn’t save this link. Check that it has no private parameters.") }
  }

  func safari() async {
    let url = location
    guard await verifyServer(), url == location else { return }
    do { try await openSafari(url) } catch { notify(error.localizedDescription) }
  }

  func togglePin() {
    window.level = window.level == .floating ? .normal : .floating
    controls.sync()
    notify(window.level == .floating ? "Kept on top" : "Window unpinned")
  }

  private func notify(_ message: String) {
    noticeTask?.cancel()
    notice = message
    noticeTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2.5))
      if !Task.isCancelled { self?.notice = nil }
    }
  }

  @discardableResult
  func verifyServer() async -> Bool {
    guard !replaced, Self.windows[address] === self else { return false }
    let server = self.server
    let live = await Task.detached(priority: .userInitiated) { server.serving() }.value
    guard Self.windows[address] === self else { return false }
    if !live {
      replaced = true
      web.stopLoading()
      failure = nil
      loading = false
      controls.sync()
    }
    return !replaced
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
    -> WKNavigationActionPolicy
  {
    guard action.targetFrame?.isMainFrame != false else { return .allow }
    guard let url = action.request.url, sameOrigin(url)
    else {
      failure = "This link leaves the local preview. Open the page in Safari to continue."
      loading = false
      return .cancel
    }
    guard await verifyServer() else { return .cancel }
    if action.targetFrame == nil {
      webView.load(action.request)
      return .cancel
    }
    return .allow
  }
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    loading = true
    failure = nil
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    loading = false
    syncNavigation()
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    loading = false
    failure = "WebKit stopped rendering this preview. Reload to try again."
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: any Error
  ) {
    loading = false
    if failure == nil && (error as NSError).code != NSURLErrorCancelled {
      failure = error.localizedDescription
    }
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error)
  {
    self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
  }
  func refresh() {
    guard !replaced else { return }
    failure = nil
    if web.url == nil { home() } else { web.reload() }
  }
}

private struct BrowserView: View {
  @ObservedObject var browser: SiteWindow

  var body: some View {
    ZStack {
      Color(nsColor: .underPageBackgroundColor)
      if browser.replaced {
        ContentUnavailableView {
          Label("This server changed", systemImage: "network.slash")
        } description: {
          Text("Select the site again in Previews to start a fresh WebKit session.")
        } actions: {
          Button("Close Preview") { browser.window.close() }
        }
      } else {
        PageView(view: browser.web)
          .frame(maxWidth: browser.width == .full ? .infinity : CGFloat(browser.width.rawValue))
        if browser.loading {
          ProgressView().controlSize(.small).padding().background(.regularMaterial, in: .circle)
        }
        if let message = browser.failure {
          VStack(spacing: 10) {
            Image(systemName: "globe").font(.largeTitle)
            Text(message).multilineTextAlignment(.center).frame(maxWidth: 310)
            HStack {
              Button("Dismiss") { browser.failure = nil }
              Button("Retry") { browser.refresh() }
            }
          }.padding(24).background(.regularMaterial, in: .rect(cornerRadius: 16))
        }
      }
    }
    .overlay(alignment: .bottom) {
      if let message = browser.notice {
        Text(message).font(.callout).multilineTextAlignment(.center).padding(.horizontal, 15)
          .padding(.vertical, 9).glassEffect().padding(18)
      }
    }
  }
}

private struct PageView: NSViewRepresentable {
  let view: WKWebView
  func makeNSView(context: Context) -> WKWebView { view }
  func updateNSView(_ nsView: WKWebView, context: Context) {}
}

@MainActor func openSafari(_ url: URL, technologyPreview: Bool = false) async throws {
  let identifier = technologyPreview ? "com.apple.SafariTechnologyPreview" : "com.apple.Safari"
  guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
    throw SafetyError("Safari is unavailable.")
  }
  _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
}
