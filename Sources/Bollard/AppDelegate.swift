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
    // AppKit then works out the Tab order when it's needed. Otherwise SwiftUI rebuilds it on every
    // layout, a third of each frame while the panel is resized.
    autorecalculatesKeyViewLoop = true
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
    glass.contentView = PanelFrame(content: host)
    contentView = glass
  }
  /// Which edges resize the panel now, and the sizes it may take. Set by the app delegate.
  var resizableEdges: () -> ResizeEdges = { [] }
  var resizeLimits: () -> (min: NSSize, max: NSSize) = {
    (NSSize(width: 1, height: 1), NSSize(width: 10_000, height: 10_000))
  }
  var resizeBegan: () -> Void = {}
  var resizeEnded: () -> Void = {}
  /// Starts moving the panel from a drag on its background.
  var grab: (NSEvent) -> Void = { _ in }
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
  private var readoutDate = Date.distantPast
  var refreshInterval: TimeInterval?
  /// Until when the open panel scans at its quickest rate, and when it was last used.
  private var livelyUntil = Date.distantPast
  private var touched = Date.distantPast
  private var settle: Task<Void, Never>?
  private var touchMonitor: Any?
  private static let livelySeconds: TimeInterval = 10
  private static let restAfter: TimeInterval = 60
  /// The screen and zoom the open panel was placed for.
  private var placed: (screen: CGRect, scale: Double)?
  var outsideMonitor: Any?
  /// When the status item's ⋯ menu last closed, on the event clock.
  private var menuClosedAt: TimeInterval = 0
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
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseDown])
    item.button?.toolTip =
      "Bollard \(Bollard.version)\(isPreview ? " Preview" : "") · \(Hotkey.description)"
    panel.configure(store: store, zoom: zoom)
    zoom.changed = { [weak self] in self?.updatePanel() }
    installResizing()
    observe()
    touchMonitor = NSEvent.addLocalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown,
    ]) { [weak self] event in
      guard let self, store.visible else { return event }
      touched = Date()
      // A panel left at rest shows figures up to ten seconds old: bring them up to date.
      if refreshInterval == 10 {
        scheduleRefresh()
        store.refresh()
      }
      return event
    }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
      guard let self, panel.isVisible, event.window == self.panel else { return event }
      if event.keyCode == 53 {
        if store.escape() { return nil }
        store.finishWelcome()
        if !store.pinned { close(reason: "escape") }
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
      Task { @MainActor in
        guard self?.store.pinned == false else { return }
        self?.close(reason: "space changed")
      }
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
    if CommandLine.arguments.contains("--show") || store.welcoming || store.pinned {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.toggle() }
    }
    #if DEBUG
      if CommandLine.arguments.contains("--scrolltest") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
          self.scrollTest = ScrollTest(in: self.panel, store: self.store)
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
        store.latest, store.threads, store.pinned, store.panelSize
      )
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.updatePanel()
        self?.observe()
      }
    }
  }
  // MARK: Placement

  private var pinApplied = false
  /// Carries the panel between the menu bar and where it floats. While it moves, a refresh
  /// leaves the frame alone rather than snap it to the end of the move.
  private lazy var spring = WindowSpring(window: panel)
  private var gliding: Bool { spring.isMoving }
  /// Set while an edge is dragged: the drag owns the frame until it ends.
  private var resizing = false
  /// Held while an edge is dragged. The panel never activates the app, so without it a busy Mac
  /// schedules the drag's frames like a background app's work.
  private var resizeActivity: NSObjectProtocol?
  /// A pinned panel floats above ordinary windows on every Space. Docking it returns it under
  /// the status item and to closing on an outside click. Returns whether the mode changed.
  @discardableResult private func applyPin() -> Bool {
    guard store.pinned != pinApplied else { return false }
    pinApplied = store.pinned
    if store.pinned {
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      removeOutsideMonitor()
    } else {
      if panel.isVisible { store.pinnedCorner = panel.frame.topLeft }
      panel.level = .popUpMenu
      panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      if panel.isVisible { observeOutsideClicks() }
    }
    return true
  }
  /// The panel's size on screen: the size you chose, at the current zoom.
  private var scaledSize: NSSize {
    NSSize(
      width: store.panelSize.width * zoom.applied, height: store.panelSize.height * zoom.applied)
  }
  private func dockedFrame(on screen: NSScreen) -> NSRect {
    let anchor: NSRect
    if let button = item.button, let window = button.window, window.screen == screen,
      !window.frame.isEmpty
    {
      anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
    } else {
      anchor = NSRect(x: screen.visibleFrame.maxX, y: screen.visibleFrame.maxY, width: 0, height: 0)
    }
    return PanelPlacement.frame(
      anchor: anchor, screen: screen.visibleFrame, desiredHeight: scaledSize.height,
      desiredWidth: scaledSize.width, maxHeight: .infinity)
  }
  /// Where picture in picture floats: where you left it, or just off the menu bar the first time.
  private func floatingFrame(on screen: NSScreen) -> NSRect {
    let size = scaledSize
    let frame =
      store.pinnedCorner.map {
        NSRect(x: $0.x, y: $0.y - size.height, width: size.width, height: size.height)
      } ?? dockedFrame(on: screen).offsetBy(dx: -24, dy: -24)
    let visible =
      NSScreen.screens.first { $0.visibleFrame.intersects(frame) }?.visibleFrame
      ?? screen.visibleFrame
    return frame.fitted(in: visible.insetBy(dx: 8, dy: 8))
  }
  private func glide(to frame: NSRect) {
    guard panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      spring.stop()
      panel.setFrame(frame, display: true)
      return
    }
    spring.move(to: frame)
  }
  /// Dragging the panel's background moves it. Dragging the docked panel tears it off into
  /// picture in picture, wherever it is dropped.
  private func grab(_ event: NSEvent) {
    spring.stop()
    if !store.pinned {
      store.pinned = true
      applyPin()
    }
    panel.performDrag(with: event)
  }
  private func installResizing() {
    panel.resizableEdges = { [weak self] in
      self?.store.pinned == true ? .all : [.left, .bottom]
    }
    panel.resizeLimits = { [weak self] in
      let scale = self?.zoom.applied ?? 1
      let screen = self?.panel.screen?.visibleFrame.size ?? NSSize(width: 4000, height: 4000)
      return (
        NSSize(width: Theme.minWidth * scale, height: Theme.minHeight * scale),
        NSSize(width: screen.width - 16, height: screen.height - 16)
      )
    }
    panel.resizeBegan = { [weak self] in
      self?.spring.stop()
      self?.resizing = true
      self?.store.resizing = true
      self?.resizeActivity = ProcessInfo.processInfo.beginActivity(
        options: .userInteractive, reason: "Resizing the panel")
    }
    panel.resizeEnded = { [weak self] in
      guard let self else { return }
      resizing = false
      store.resizing = false
      resizeActivity.map(ProcessInfo.processInfo.endActivity)
      resizeActivity = nil
      NotificationCenter.default.post(name: .panelResizeEnded, object: nil)
      store.panelSize = CGSize(
        width: (panel.frame.width / zoom.applied).rounded(),
        height: (panel.frame.height / zoom.applied).rounded())
      if store.pinned { store.pinnedCorner = panel.frame.topLeft }
      placed = nil
    }
    panel.grab = { [weak self] in self?.grab($0) }
    NotificationCenter.default.addObserver(
      forName: NSWindow.didMoveNotification, object: panel, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.store.pinned, self.panel.isVisible, !self.gliding, !self.resizing
        else { return }
        self.store.pinnedCorner = self.panel.frame.topLeft
      }
    }
  }
  func updatePanel() {
    let modeChanged = applyPin()
    scheduleRefresh()
    updateShortcut()
    scheduleSampling()
    let workloads = store.scan?.workloads ?? []
    let servers = workloads.filter { $0.section == .servers }
    let title = MenuBar.title(
      store.readouts, servers: servers.count, exposed: servers.contains { $0.exposed },
      agents: workloads.filter { $0.section == .agents && !$0.sharedHost }.count
        + store.threads.filter { $0.parent == nil }.count, system: store.latest)
    if let button = item.button, !button.attributedTitle.isEqual(to: title) {
      button.attributedTitle = title
    }
    guard store.visible, !resizing,
      let screen = store.pinned && panel.isVisible ? panel.screen ?? clickScreen : clickScreen
    else { return }
    let scale = zoom.fit(screen.visibleFrame, width: store.panelSize.width)
    if zoom.applied != scale {
      zoom.applied = scale
      panel.round(scale)
    }
    if store.pinned {
      if modeChanged || !panel.isVisible {
        glide(to: floatingFrame(on: screen))
        return
      }
      // Zooming a floating panel keeps its top-left corner where you put it.
      let size = scaledSize
      guard !gliding,
        abs(panel.frame.width - size.width) > 1 || abs(panel.frame.height - size.height) > 1
      else { return }
      let top = panel.frame.topLeft
      panel.setFrame(
        NSRect(x: top.x, y: top.y - size.height, width: size.width, height: size.height)
          .fitted(in: screen.visibleFrame.insetBy(dx: 8, dy: 8)), display: true)
      return
    }
    // An open panel stays where it opened, under the pointer, even as the menu bar item and its
    // neighbours change width with their counts. Opening again, zooming, resizing, docking or a
    // new screen moves it.
    if !modeChanged, panel.isVisible, let placed, placed.screen == screen.visibleFrame,
      placed.scale == scale
    {
      return
    }
    placed = (screen.visibleFrame, scale)
    let frame = dockedFrame(on: screen)
    if modeChanged {
      glide(to: frame)
    } else if !gliding,
      abs(panel.frame.height - frame.height) > 1 || abs(panel.frame.minY - frame.minY) > 1
        || abs(panel.frame.minX - frame.minX) > 1
        || abs(panel.frame.width - frame.width) > 1
    {
      panel.setFrame(frame, display: true)
    }
  }
  /// Where the click came from: the status item that was clicked, or the menu bar's screen for the hotkey.
  var clickScreen: NSScreen? { item.button?.window?.screen ?? NSScreen.main }
  @objc func statusClick() {
    // The click that dismisses the ⋯ menu also reaches the icon. It was pressed while the menu was
    // still open, so it only closes the menu, as a second click on any menu bar item does.
    if let event = NSApp.currentEvent, event.timestamp <= menuClosedAt { return }
    if NSApp.currentEvent?.type == .rightMouseDown {
      showOptionsMenu()
      return
    }
    toggle()
  }
  /// A right-click opens the ⋯ menu straight from the status item, the way other menu bar items do.
  private func showOptionsMenu() {
    let menu = NSHostingMenu(rootView: OptionsMenuItems(store: store).environment(zoom))
    item.menu = menu
    item.button?.performClick(nil)
    item.menu = nil
    menuClosedAt = ProcessInfo.processInfo.systemUptime
  }
  @objc func toggle() {
    // A panel left open on another Space or display is invisible here; treat it as closed and reopen
    // where the user is, instead of silently closing it.
    let here =
      panel.isVisible && (store.pinned || (panel.isOnActiveSpace && panel.screen == clickScreen))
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
      livelyUntil = Date().addingTimeInterval(Self.livelySeconds)
      touched = Date()
      sampleSystem()
      scheduleRefresh()
      store.refreshNow()
      updatePanel()
      panel.makeKeyAndOrderFront(nil)
      if !isHarness { Task { @MainActor in self.store.readLoginItem() } }
      if !store.pinned { observeOutsideClicks() }
      log.info(
        "opened on \(self.panel.screen?.localizedName ?? "unknown screen", privacy: .public)")
    }
  }
  /// The whole-Mac sampler reads a few kernel counters every two seconds and launches no
  /// processes, so it keeps running while the panel is closed. Opening the panel then shows current
  /// rates and a full graph at once instead of a dash and an empty trace.
  func scheduleSampling() {
    if store.visible { store.publishSamples() }
    let tolerance = store.visible || store.readouts.contains(where: \.sampled) ? 0.3 : 1.0
    if let sampling {
      sampling.tolerance = tolerance
      return
    }
    sampler = SystemSampler()
    sampling = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.sampleSystem()
      }
    }
    sampling?.tolerance = tolerance
    // The first reading only sets the baseline, so rates appear after a short first interval.
    sampling?.fireDate = Date().addingTimeInterval(0.25)
  }
  private func sampleSystem() {
    guard let sampler else { return }
    // A sample taken mid-scroll waits in the buffer; the next one after the scroll publishes it.
    let sample = sampler.sample()
    if sample.hasRates || store.samples.isEmpty {
      // Every sample is kept, but the graphs and readouts redraw at the scan's pace: every two
      // seconds just after the panel opens, then every five, Activity Monitor's default, when the
      // graphs are published with the scan so the panel lays out once for both. Each readout
      // change makes AppKit render the status item again for every display.
      let now = Date()
      let due = store.visible && now < livelyUntil
      store.record(sample, publish: due && !store.moving)
      if store.readouts.contains(where: \.sampled), due || now.timeIntervalSince(readoutDate) >= 4.5
      {
        store.latest = sample
        readoutDate = now
      }
    }
  }
  /// The open panel scans every two seconds for a moment after it opens, while someone is likely
  /// watching for a change, every five while it's in use, as Activity Monitor does, and every ten
  /// once it has gone a minute untouched, as a pinned panel can for hours. A scan of a busy Mac
  /// costs 20 to 35 ms and the panel's redraw about as much again, so the panel open at two
  /// seconds spent over 3% of a core.
  func scheduleRefresh() {
    let now = Date()
    let rested = touched.addingTimeInterval(Self.restAfter)
    let interval: TimeInterval =
      store.visible
      ? (now < livelyUntil ? 2 : now < rested ? 5 : 10) : (store.isQuiet ? 120 : 30)
    settle?.cancel()
    if store.visible, let next = [livelyUntil, rested].filter({ $0 > now }).min() {
      settle = Task { [weak self] in
        try? await Task.sleep(for: .seconds(next.timeIntervalSince(now) + 0.1))
        guard !Task.isCancelled else { return }
        self?.scheduleRefresh()
      }
    }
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
        // The menu bar sends clicks on the screen's top pixel to the item too, but that pixel sits
        // at the frame's maxY, which contains() excludes, so check the column above the item.
        if let button = self.item.button, let window = button.window {
          let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
          let onItem = { (p: NSPoint) in
            p.x >= frame.minX && p.x <= frame.maxX && p.y >= frame.minY
              && p.y <= (window.screen?.frame.maxY ?? frame.maxY)
          }
          if onItem(NSEvent.mouseLocation) || onItem(location) { return }
        }
        self.close(reason: "outside click")
      }
    }
  }
  private func removeOutsideMonitor() {
    guard let monitor = outsideMonitor else { return }
    NSEvent.removeMonitor(monitor)
    outsideMonitor = nil
  }
  func close(reason: String = "close") {
    guard store.visible || panel.isVisible else { return }
    log.info("close: \(reason, privacy: .public)")
    removeOutsideMonitor()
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
