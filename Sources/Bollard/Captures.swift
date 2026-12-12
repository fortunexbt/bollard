import AppKit
import BollardCore
import ImageIO
import SwiftUI

struct CaptureGroup: Identifiable {
  let project: String
  let files: [ProjectCapture]
  var id: String { "project-shots:" + project }
}

extension Store {
  var captureGroups: [CaptureGroup] {
    guard showCaptures, filter == nil, !captures.isEmpty else { return [] }
    let explicit = Set(shelf.filter(\.isImage).map(\.url))
    let words = search.lowercased().split(whereSeparator: \.isWhitespace)
    let matches = captures.filter { item in
      if explicit.contains(item.url) { return false }
      let text = (item.project + " " + item.url.lastPathComponent).lowercased()
      return words.allSatisfy { text.contains($0) }
    }
    let projects = Dictionary(grouping: matches, by: \.project)
    var seen = Set<String>()
    return matches.compactMap { file in
      guard seen.insert(file.project).inserted, let files = projects[file.project] else {
        return nil
      }
      return CaptureGroup(project: file.project, files: files)
    }
  }

  func visit(_ group: CaptureGroup) {
    guard showCaptures, let file = group.files.first else { return }
    // A filename search can open an older image. Preserve that selection until Follow Latest is chosen.
    let latest = captures.first(where: { $0.project == group.project })?.id == file.id
    (NSApp.delegate as? AppDelegate)?.close(reason: "gallery")
    GalleryWindow.show(group, store: self, following: latest)
  }
}

/// One bounded decode at a time, never on the main actor. No thumbnail cache on disk.
actor ScreenshotReader {
  static let shared = ScreenshotReader()
  func read(_ file: ProjectCapture, pixels: Int) throws -> CGImage {
    try Task.checkCancellation()
    let image = try thumbnail(try file.verifiedURL(), pixels: pixels)
    try Task.checkCancellation()
    try file.checkIdentity()
    return image
  }
  func read(_ id: UUID, pixels: Int) throws -> CGImage {
    try Task.checkCancellation()
    let url = try PreviewShelf.url(for: id)
    guard url.isFileURL else { throw SafetyError("No image available.") }
    return try thumbnail(url, pixels: pixels)
  }

  func read(file: URL, pixels: Int) throws -> CGImage {
    try Task.checkCancellation()
    guard let url = PreviewShelf.image(at: file.path) else {
      throw SafetyError("No image available.")
    }
    return try thumbnail(url, pixels: pixels)
  }

  private func thumbnail(_ url: URL, pixels: Int) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
          kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    else { throw SafetyError("The screenshot could not be opened.") }
    return image
  }
}

struct CaptureStrip: View {
  let store: Store
  let groups: [CaptureGroup]
  var body: some View {
    HStack {
      Label("Recent screenshots", systemImage: "photo.on.rectangle")
        .font(.system(size: 12, weight: .semibold))
      Spacer()
      Button {
        NSWorkspace.shared.open(
          FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/Screenshots"))
      } label: {
        Image(systemName: "folder").frame(width: 22, height: 22)
      }
      .buttonStyle(.plain).help("Open Screenshots in Finder").accessibilityLabel(
        "Open Screenshots in Finder")
      Menu {
        Text("From project folders in ~/Pictures/Screenshots")
        Text("Up to 12 images per project from the last day")
        Button("Refresh Screenshots") { store.refreshCaptures += 1 }
        Button("Hide Screenshots") { store.showCaptures = false }
      } label: {
        Image(systemName: "ellipsis").frame(width: 19, height: 22)
      }
      .menuButton("Screenshot options")
    }.foregroundStyle(.secondary).padding(.horizontal, 9).frame(height: 27)
    ScrollViewReader { reader in
      ScrollView(.horizontal) {
        LazyHStack(alignment: .top, spacing: 10) {
          ForEach(groups) { group in
            if let file = group.files.first {
              Button {
                store.visit(group)
              } label: {
                VStack(alignment: .leading, spacing: 5) {
                  ShotTile(
                    file: file, selected: store.previewSelection == group.id,
                    count: group.files.count
                  ).frame(width: 128, height: 75)
                  Text(group.project).font(.system(size: 11, weight: .medium))
                    .truncationMode(.middle).lineLimit(1).frame(width: 128, alignment: .leading)
                }.contentShape(.rect)
              }.buttonStyle(.plain).id(group.id)
                .help(
                  "\(file.url.lastPathComponent) · \(file.date.formatted(.relative(presentation: .named)))"
                )
                .accessibilityLabel("\(group.project), \(group.files.count) recent screenshots")
                .accessibilityHint("Open gallery")
            }
          }
        }.padding(.horizontal, 9).padding(.vertical, 3)
      }.scrollIndicators(.hidden).frame(height: 105)
        .onChange(of: store.previewSelection) { _, id in if let id { reader.scrollTo(id) } }
    }.padding(.bottom, 4)
  }
}

private struct ShotTile: View {
  let file: ProjectCapture
  let selected: Bool
  var count = 0
  @State private var loaded: (id: String, image: CGImage?)?
  var body: some View {
    Rectangle().fill(.fill.quaternary)
      .overlay {
        if let loaded, loaded.id == file.id, let image = loaded.image {
          // A page screenshot reads from its header, so the crop keeps the top.
          Image(decorative: image, scale: 2).resizable().scaledToFill()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
          Image(systemName: loaded?.id == file.id ? "photo.badge.exclamationmark" : "photo")
            .foregroundStyle(.secondary)
        }
      }
      .clipShape(.rect(cornerRadius: 9))
      .overlay(alignment: .topTrailing) {
        if count > 1 {
          Label(String(count), systemImage: "square.on.square")
            .font(.system(size: 10, weight: .medium)).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3).background(
              .black.opacity(0.59), in: .capsule
            )
            .padding(5)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if count > 0 {
          Text(file.date.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)))
            .font(.system(size: 10, weight: .medium)).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2).background(
              .black.opacity(0.59), in: .capsule
            )
            .padding(5)
        }
      }
      .overlay {
        RoundedRectangle(cornerRadius: 9).strokeBorder(
          selected ? Color.accentColor : Color.primary.opacity(0.13),
          lineWidth: selected ? 2.5 : 0.6)
      }
      .task(id: file.id) {
        let shot = try? await ScreenshotReader.shared.read(file, pixels: 340)
        if !Task.isCancelled { loaded = (file.id, shot) }
      }
  }
}

@MainActor final class GalleryWindow: NSObject, NSWindowDelegate {
  static private(set) var open: [String: GalleryWindow] = [:]
  let window: NSWindow
  let id: String
  static func show(_ group: CaptureGroup, store: Store, following: Bool) {
    let gallery = open[group.id] ?? GalleryWindow(group)
    open[group.id] = gallery
    gallery.window.contentView = NSHostingView(
      rootView: Gallery(
        group: group, window: gallery.window, store: store, following: following))
    if !isHarness {
      gallery.window.makeKeyAndOrderFront(nil)
      NSApp.activate()
    }
  }

  private init(_ group: CaptureGroup) {
    id = group.id
    let size = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 900)
    window = NSWindow(
      contentRect: NSRect(
        x: 0, y: 0, width: min(1120, size.width * 0.8), height: min(880, size.height * 0.87)),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    super.init()
    window.title = group.project + " — Bollard"
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.contentMinSize = CGSize(width: 490, height: 345)
    window.center()
  }
  func windowWillClose(_ notification: Notification) {
    window.contentView = nil
    Self.open[id] = nil
  }
}

private struct Gallery: View {
  let group: CaptureGroup
  let window: NSWindow
  let store: Store
  @State private var files: [ProjectCapture]
  @State private var following: Bool
  @State private var focused = false
  @State private var index = 0
  @State private var loaded: (id: String, image: CGImage)?
  @State private var failure: (id: String, message: String)?
  @State private var watchError: String?
  @State private var zoomed = false

  init(group: CaptureGroup, window: NSWindow, store: Store, following: Bool) {
    self.group = group
    self.window = window
    self.store = store
    _files = State(initialValue: group.files)
    _following = State(initialValue: following)
  }

  private var file: ProjectCapture? { files.indices.contains(index) ? files[index] : nil }
  private var watching: Bool { focused && following && store.showCaptures }
  private var subtitle: String {
    guard let file else { return "No recent screenshots" }
    return "\(index + 1) of \(files.count) · \(file.url.lastPathComponent)"
  }

  var body: some View {
    VStack(spacing: 0) {
      controls
      Divider()
      ZStack {
        Color(nsColor: .underPageBackgroundColor)
        if let file {
          if let loaded, loaded.id == file.id {
            let photo = Image(loaded.image, scale: 1, label: Text(file.url.lastPathComponent))
            if zoomed {
              ScrollView([.horizontal, .vertical]) { photo }
            } else {
              photo.resizable().scaledToFit().onTapGesture(count: 2) { zoomed = true }
            }
          } else if let failure, failure.id == file.id {
            Text(failure.message).foregroundStyle(.secondary)
          } else {
            ProgressView().controlSize(.small)
          }
        } else {
          ContentUnavailableView(
            watchError ?? "No recent screenshots", systemImage: "photo.on.rectangle",
            description: Text(
              following
                ? "Waiting for a new screenshot in \(group.project)."
                : "Follow Latest to check again."))
        }
      }
      .task(id: file?.id) {
        zoomed = false
        loaded = nil
        failure = nil
        guard let target = file else { return }
        do {
          let shot = try await ScreenshotReader.shared.read(target, pixels: 3840)
          if !Task.isCancelled && target.id == file?.id { loaded = (target.id, shot) }
        } catch {
          if !Task.isCancelled && target.id == file?.id {
            failure = (target.id, error.localizedDescription)
          }
        }
      }
      if files.count > 1 {
        Divider()
        filmstrip
      }
    }
    .onExitCommand { window.close() }
    .onAppear { focused = window.isKeyWindow }
    .onReceive(
      NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: window)
    ) { _ in focused = true }
    .onReceive(
      NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: window)
    ) { _ in focused = false }
    .onChange(of: subtitle, initial: true) { _, value in window.subtitle = value }
    .onChange(of: store.showCaptures) { _, enabled in if !enabled { window.close() } }
    .task(id: watching) {
      guard watching, let anchor = group.files.first else { return }
      do {
        try await ProjectCaptures.follow(anchor) { fresh in
          guard !Task.isCancelled, watching, files != fresh else { return }
          index = 0
          files = fresh
        }
      } catch {
        guard !Task.isCancelled, watching else { return }
        following = false
        watchError = error.localizedDescription
        files = []
      }
    }
  }

  private var controls: some View {
    HStack(spacing: 12) {
      Button {
        select(index - 1)
      } label: {
        Image(systemName: "chevron.left")
      }
      .keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
      .help("Newer screenshot").accessibilityLabel("Newer screenshot")
      Text("\(file == nil ? 0 : index + 1) / \(files.count)").monospacedDigit().foregroundStyle(
        .secondary)
      Button {
        select(index + 1)
      } label: {
        Image(systemName: "chevron.right")
      }
      .keyboardShortcut(.rightArrow, modifiers: []).disabled(index + 1 >= files.count)
      .help("Older screenshot").accessibilityLabel("Older screenshot")
      Text(file?.url.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle).textSelection(
        .enabled
      )
      .frame(maxWidth: .infinity).help(file?.url.path ?? "")
      Button {
        following.toggle()
        if following {
          watchError = nil
          index = 0
        }
      } label: {
        Label(
          "Follow Latest", systemImage: following ? "dot.radiowaves.left.and.right" : "forward.end"
        )
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(following ? Color.accentColor : Color.primary)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(
          following ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.1), in: Capsule())
      }
      .fixedSize().keyboardShortcut("l")
      .help(
        following
          ? "Pause Follow Latest (⌘L)" : "Jump to the latest screenshot and follow new ones (⌘L)"
      )
      .accessibilityValue(following ? "On" : "Off")
      Button {
        zoomed.toggle()
      } label: {
        Image(systemName: zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass")
      }
      .disabled(loaded == nil).help(zoomed ? "Fit to window" : "Enlarge")
      .accessibilityLabel(zoomed ? "Fit to window" : "Enlarge")
      Button {
        open(inFinder: true)
      } label: {
        Image(systemName: "folder")
      }
      .disabled(file == nil).help("Show in Finder").accessibilityLabel("Show in Finder")
      Button("Preview", systemImage: "arrow.up.right.square") { open(inFinder: false) }
        .keyboardShortcut("o").fixedSize().disabled(file == nil)
    }.buttonStyle(.borderless).padding(.horizontal, 18).font(.system(size: 12)).frame(height: 44)
  }

  private var filmstrip: some View {
    ScrollViewReader { reader in
      ScrollView(.horizontal) {
        LazyHStack(spacing: 8) {
          ForEach(files) { shot in
            Button {
              if let i = files.firstIndex(where: { $0.id == shot.id }) { select(i) }
            } label: {
              ShotTile(file: shot, selected: shot.id == file?.id).frame(width: 74, height: 50)
            }.buttonStyle(.plain).id(shot.id).accessibilityLabel(shot.url.lastPathComponent)
              .help(shot.url.lastPathComponent)
          }
        }.padding(.horizontal, 16)
      }.scrollIndicators(.hidden).frame(height: 74)
        .onChange(of: file?.id) { _, id in if let id { reader.scrollTo(id) } }
    }
  }

  private func select(_ i: Int) {
    guard files.indices.contains(i), i != index else { return }
    following = false
    index = i
  }

  private func open(inFinder: Bool) {
    guard let target = file else { return }
    Task {
      do {
        let url = try await Task.detached { try target.verifiedURL() }.value
        guard store.showCaptures, window.isVisible, target.id == file?.id else { return }
        if inFinder {
          NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
          try await openPreview(url)
        }
      } catch {
        guard target.id == file?.id else { return }
        failure = (target.id, error.localizedDescription)
        loaded = nil
      }
    }
  }
}

@MainActor func openPreview(_ url: URL) async throws {
  guard
    let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview")
  else {
    throw SafetyError("Preview is unavailable.")
  }
  _ = try await NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: .init())
}
