import AppKit
import BollardCore
import ServiceManagement
import SwiftUI
import os

final class MenuPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  private let glass = NSGlassEffectView()

  func configure(store: Store, zoom: PanelZoom = PanelZoom()) {
    title = isPreview ? "Bollard Preview" : "Bollard"
    level = .popUpMenu
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    hidesOnDeactivate = false
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    // The panel is a surface, not a control: interactive glass darkens the whole panel on every
    // press. The glass also paints faintly outside its corner radius, which gives a borderless
    // window a square shadow, so the layer is clipped to the same rounded shape.
    glass.wantsLayer = true
    glass.layer?.cornerCurve = .continuous
    glass.layer?.masksToBounds = true
    round(zoom.applied)
    // Only Bollard sizes the panel. By default a hosting view resizes its window to fit the
    // SwiftUI content, so the panel would follow the list as rows come and go.
    let host = NSHostingView(rootView: ZoomedPanel(store: store, zoom: zoom))
    host.sizingOptions = []
    glass.contentView = host
    contentView = glass
  }
  /// The glass corner follows the panel's scale, so the content's own corner lines up with it.
  func round(_ scale: Double) {
    glass.cornerRadius = Theme.radius * scale
    glass.layer?.cornerRadius = Theme.radius * scale
  }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  let store = Store()
  let zoom = PanelZoom(saves: true)
  let panel = MenuPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  var item: NSStatusItem!
  #if DEBUG
    var scrollTest: ScrollTest?
  #endif
  var timer: Timer?
  var sampling: Timer?
  var sampler: SystemSampler?
  private var lastSample: Date?
  var refreshInterval: TimeInterval?
  /// The screen and zoom the open panel was placed for.
  private var placed: (screen: CGRect, scale: Double)?
  var outsideMonitor: Any?
  var keyMonitor: Any?
  var spaceObserver: NSObjectProtocol?
  let log = Logger(subsystem: "com.fortunexbt.bollard", category: "panel")
  lazy var hotkey = Hotkey { [weak self] in self?.toggle() }

  func applicationDidFinishLaunching(_ note: Notification) {
    NSApp.setActivationPolicy(.accessory)
    Self.installMenu()
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.image =
      Self.menuBarIcon
      ?? NSImage(systemSymbolName: "server.rack", accessibilityDescription: "Bollard")
    item.button?.target = self
    item.button?.action = #selector(statusClick)
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    item.button?.toolTip =
      "Bollard \(Bollard.version)\(isPreview ? " Preview" : "") · \(Hotkey.description)"
    panel.configure(store: store, zoom: zoom)
    zoom.changed = { [weak self] in self?.updatePanel() }
    observe()
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
      guard let self, panel.isVisible, event.window == self.panel else { return event }
      if event.keyCode == 53 {
        if store.escape() { return nil }
        store.finishWelcome()
        close(reason: "escape")
        return nil
      }
      if event.keyCode == 3, event.modifierFlags.contains(.command) {  // ⌘F
        guard store.plan == nil, !store.welcoming else { return nil }
        if store.inspecting != nil || store.inspectingThread != nil { store.resetSelection() }
        store.focusRequest += 1
        return nil
      }
      if zoom.handle(event) { return nil }
      return store.handle(event) ? nil : event
    }
    spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.close(reason: "space changed") }
    }
    updateShortcut()
    if store.notify { store.notifier.prepare() }
    store.updater.idle = { [weak self] in
      guard let self else { return false }
      // Nothing open and nothing in flight: the relaunch goes unnoticed.
      return !panel.isVisible && store.acting.isEmpty
        && !NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
    }
    store.updater.start()
    scheduleSampling()
    store.refresh()
    scheduleRefresh()
    if CommandLine.arguments.contains("--enable-login") {
      do { try SMAppService.mainApp.register() } catch {
        store.error = "Launch at login: \(error.localizedDescription)"
      }
    }
    // A menu bar app opened from Finder shows nothing by default, so the first launch opens the
    // panel under its icon with a welcome.
    if CommandLine.arguments.contains("--show") || store.welcoming {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.toggle() }
    }
    #if DEBUG
      if CommandLine.arguments.contains("--scrolltest") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
          self.scrollTest = ScrollTest(in: self.panel)
        }
      }
    #endif
  }
  /// An accessory app has no visible menu bar. AppKit still needs the responder-chain commands
  /// for editing search fields, web content and closing resizable preview windows.
  static func installMenu() {
    let main = NSMenu()
    func section(_ title: String) -> NSMenu {
      let menu = NSMenu(title: title)
      main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
      return menu
    }
    let application = section("Bollard")
    application.addItem(
      withTitle: isPreview ? "Quit Bollard Preview" : "Quit Bollard",
      action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let file = section("File")
    file.addItem(
      withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    file.addItem(
      withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    let edit = section("Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(
      withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    NSApp.mainMenu = main
  }
  private func updateShortcut() {
    if !store.hotkeyEnabled {
      hotkey.unregister()
      return
    }
    guard !hotkey.register() else { return }
    store.hotkeyEnabled = false
    store.error =
      "\(Hotkey.description) is unavailable. Enable the shortcut again after freeing it."
  }
  /// The bollard glyph as a template image, so it follows the menu bar's colours.
  static var menuBarIcon: NSImage? {
    guard let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "pdf"),
      let image = NSImage(contentsOf: url)
    else { return nil }
    image.isTemplate = true
    image.size = NSSize(width: 18, height: 18)
    image.accessibilityDescription = "Bollard"
    guard isPreview else { return image }
    let marked = NSImage(size: NSSize(width: 26, height: 18), flipped: false) { _ in
      image.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
      ("4" as NSString).draw(
        at: NSPoint(x: 17, y: 5),
        withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold)])
      return true
    }
    marked.isTemplate = true
    marked.accessibilityDescription = "Bollard 4 Preview"
    return marked
  }
  /// Follows everything the status item and the panel's frame are derived from.
  func observe() {
    withObservationTracking {
      _ = (
        store.scan?.date, store.showStats, store.visible, store.hotkeyEnabled, store.readouts,
        store.system, store.threads
      )
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.updatePanel()
        self?.observe()
      }
    }
  }
  func updatePanel() {
    scheduleRefresh()
    updateShortcut()
    scheduleSampling()
    let workloads = store.scan?.workloads ?? []
    let servers = workloads.filter { $0.section == .servers }
    let title = MenuBar.title(
      store.readouts, servers: servers.count, exposed: servers.contains { $0.exposed },
      agents: workloads.filter { $0.section == .agents && !$0.sharedHost }.count
        + store.threads.filter { $0.parent == nil }.count, system: store.system)
    if let button = item.button, !button.attributedTitle.isEqual(to: title) {
      button.attributedTitle = title
    }
    guard store.visible, let screen = clickScreen else { return }
    let anchor: NSRect
    if let button = item.button, let window = button.window, window.screen == screen,
      !window.frame.isEmpty
    {
      anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
    } else {
      anchor = NSRect(x: screen.visibleFrame.maxX, y: screen.visibleFrame.maxY, width: 0, height: 0)
    }
    let scale = zoom.fit(screen.visibleFrame)
    if zoom.applied != scale {
      zoom.applied = scale
      panel.round(scale)
    }
    // An open panel stays where it opened, under the pointer, even as the menu bar item and its
    // neighbours change width with their counts. Opening again, zooming or a new screen moves it.
    if panel.isVisible, let placed, placed.screen == screen.visibleFrame, placed.scale == scale {
      return
    }
    placed = (screen.visibleFrame, scale)
    let frame = PanelPlacement.frame(
      anchor: anchor, screen: screen.visibleFrame, desiredHeight: Theme.height * scale,
      desiredWidth: Theme.width * scale, maxHeight: 760 * scale)
    if abs(panel.frame.height - frame.height) > 1 || abs(panel.frame.minY - frame.minY) > 1
      || abs(panel.frame.minX - frame.minX) > 1
      || abs(panel.frame.width - frame.width) > 1
    {
      panel.setFrame(frame, display: true)
    }
  }
  /// Where the click came from: the status item that was clicked, or the menu bar's screen for the hotkey.
  var clickScreen: NSScreen? { item.button?.window?.screen ?? NSScreen.main }
  @objc func statusClick() {
    if NSApp.currentEvent?.type == .rightMouseUp {
      store.page = .previews
      store.search = ""
      store.filter = nil
      store.resetSelection()
      if !panel.isVisible || !panel.isOnActiveSpace || panel.screen != clickScreen {
        toggle()
      } else {
        store.refreshNow()
        store.focusRequest += 1
      }
      return
    }
    toggle()
  }
  @objc func toggle() {
    // A panel left open on another Space or display is invisible here; treat it as closed and reopen
    // where the user is, instead of silently closing it.
    let here = panel.isVisible && panel.isOnActiveSpace && panel.screen == clickScreen
    log.info(
      "toggle: visible=\(self.panel.isVisible) onActiveSpace=\(self.panel.isOnActiveSpace) sameScreen=\(self.panel.screen == self.clickScreen)"
    )
    if here {
      close(reason: "toggle")
    } else {
      if panel.isVisible { panel.orderOut(nil) }
      placed = nil
      store.visible = true
      store.opened += 1
      scheduleRefresh()
      store.refreshNow()
      updatePanel()
      panel.makeKeyAndOrderFront(nil)
      if !isHarness { Task { @MainActor in self.store.readLoginItem() } }
      observeOutsideClicks()
      log.info(
        "opened on \(self.panel.screen?.localizedName ?? "unknown screen", privacy: .public)")
    }
  }
  /// The whole-Mac sampler runs while a readout is visible. Process scans have their own timer.
  func scheduleSampling() {
    let wanted = (store.visible && store.showStats) || store.readouts.contains { $0.sampled }
    guard wanted != (sampling != nil) else { return }
    sampling?.invalidate()
    sampling = nil
    guard wanted else { return }
    if let lastSample, Date().timeIntervalSince(lastSample) > 8 {
      store.samples.removeAll()
      sampler = nil
    }
    if sampler == nil { sampler = SystemSampler() }
    sampleSystem()
    let first = store.system?.hasRates == true ? 2.0 : 0.45
    sampling = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.sampleSystem()
      }
    }
    sampling?.tolerance = 0.3
    sampling?.fireDate = Date().addingTimeInterval(first)
  }
  private func sampleSystem() {
    guard let sampler, !store.moving else { return }
    let sample = sampler.sample()
    if sample.hasRates || store.samples.isEmpty { store.record(sample) }
    lastSample = Date()
  }
  func scheduleRefresh() {
    let interval: TimeInterval =
      store.visible ? (store.isQuiet ? 4 : 2) : (store.isQuiet ? 120 : 30)
    guard refreshInterval != interval else { return }
    refreshInterval = interval
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self, !self.store.busy else { return }
        self.store.refresh()
      }
    }
    timer?.tolerance = store.visible ? 0.5 : (store.isQuiet ? 20 : 5)
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard store.acting.isEmpty else {
      store.notice = "A shutdown is still finishing. Quit again once it completes."
      return .terminateCancel
    }
    return .terminateNow
  }
  func applicationWillTerminate(_ note: Notification) {
    store.updater.installOnQuit()
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !panel.isVisible { toggle() }
    return false
  }
  func observeOutsideClicks() {
    guard outsideMonitor == nil else { return }
    outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown])
    { [weak self] event in
      // Global events carry screen coordinates; a synthetic click may not move the cursor, so check both.
      let location = event.locationInWindow
      Task { @MainActor in
        guard let self else { return }
        // A click on the status item itself belongs to toggle(), not to "clicked elsewhere".
        if let button = self.item.button, let window = button.window {
          let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
          if frame.contains(NSEvent.mouseLocation) || frame.contains(location) { return }
        }
        self.close(reason: "outside click")
      }
    }
  }
  func close(reason: String = "close") {
    guard store.visible || panel.isVisible else { return }
    log.info("close: \(reason, privacy: .public)")
    if let monitor = outsideMonitor {
      NSEvent.removeMonitor(monitor)
      outsideMonitor = nil
    }
    panel.orderOut(nil)
    store.visible = false
    store.captures = []
    store.readings = []
    scheduleSampling()
    scheduleRefresh()
    store.resetSelection()
    store.scrolling = false
    store.search = ""
    store.notice = nil
  }
}
