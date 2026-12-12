#if DEBUG
  import AppKit
  import BollardCore
  import QuartzCore
  import SwiftUI

  /// Development aid, debug builds only: draws the panel for the live process table into a PNG
  /// without putting a window on screen, so layout can be reviewed while the Mac is in use.
  /// `swift run Bollard --render out.png [name-or-pid-to-expand] [search]`
  @MainActor enum Render {
    static func run(to path: String, expanding target: String?, search: String, light: Bool)
      throws
    {
      _ = NSApplication.shared
      NSApp.setActivationPolicy(.accessory)
      NSApp.finishLaunching()
      let store = Store()
      func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
      }
      let demo = flags.contains("--demo")
      if demo {
        // Public screenshots must be reproducible without observing the machine.
        SiteDemo.install(store)
      } else {
        // The second scan measures CPU relative to the first.
        store.visible = true
        let sampler = SystemSampler()
        store.refresh()
        for _ in 0..<(flags.contains("--glass") ? 12 : 4) {
          spin(flags.contains("--glass") ? 0.65 : 0.44)
          store.record(sampler.sample())
        }
        store.refresh()
        let deadline = Date().addingTimeInterval(30)
        while store.busy && Date() < deadline { spin(0.1) }
      }
      guard store.scan != nil else { throw SafetyError(store.error ?? "No scan available.") }
      if flags.contains("--previews") {
        store.page = .previews
        if let root = ProcessInfo.processInfo.environment["BOLLARD_RENDER_CAPTURES"] {
          store.showCaptures = true
          // The demo panel stays invisible, so its capture task never runs: load the sample folder here.
          if demo {
            let folder = URL(fileURLWithPath: root)
            store.captures = ProjectCaptures.recent(root: folder)
            store.agentShots = [
              DemoSamples.agentShot(
                folder.appendingPathComponent("Orbit/checkout-phone.webp"),
                date: Date().addingTimeInterval(-9 * 60 - 10), project: "Orbit", agent: "Codex",
                sent: true, hidden: 3)
            ]
          }
        }
        if !demo && store.showConversations {
          store.agentReader.update()
          store.agentVisits = store.agentReader.visits
          store.agentShots = store.agentReader.shots
        }
      }
      if flags.contains("--welcome") { store.welcoming = true }
      if flags.contains("--sessions") { store.page = .sessions }
      if flags.contains("--review") { store.page = .review }
      if flags.contains("--projects") { store.page = .projects }
      if flags.contains("--cpu") { store.metric = .cpu }
      if flags.contains("--memory") { store.metric = .memory }
      if flags.contains("--processes") { store.byProcess = true }
      if demo && store.showsProcesses {
        SiteDemo.installReadings(store)
      } else if store.showsProcesses {
        Task { await store.loadProcessReadings() }
        let deadline = Date().addingTimeInterval(25)
        while store.readings.isEmpty && store.readingsError == nil && Date() < deadline {
          spin(0.05)
        }
        guard !store.readings.isEmpty else {
          throw SafetyError(store.readingsError ?? "No process readings.")
        }
      }
      if flags.contains("--conversation") {
        store.page = .sessions
        let deadline = Date().addingTimeInterval(6)
        while store.threads.isEmpty && Date() < deadline { spin(0.1) }
        guard let thread = store.conversationGroups.first?.root else {
          throw SafetyError("No conversations observed.")
        }
        store.showConversation(thread)
      }
      store.search = search
      // Expanding lanes for the picture must not outlive it: the set is saved as a preference.
      let collapsed = store.collapsed
      defer { store.collapsed = collapsed }
      if let target {
        store.collapsed = []
        if let w = store.visibleRows.first(where: {
          $0.name == target || String($0.root.pid) == target || $0.section.rawValue == target
        }) {
          store.select(w)
        } else {
          throw SafetyError("Row unavailable.")
        }
      }
      if flags.contains("--glass") {
        try captureGlass(store: store, path: path, light: light)
        return
      }
      if flags.contains("--gallery") {
        try captureGallery(store: store, path: path, light: light)
        return
      }
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: Theme.width, height: 600), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
      let background =
        flags.contains("--transparent") ? Color.clear : Color(nsColor: .windowBackgroundColor)
      window.isOpaque = false
      window.backgroundColor = .clear
      let host = NSHostingView(
        rootView: Panel(store: store).background(background))
      window.contentView = host
      spin(0.5)
      window.setContentSize(panelSize)
      spin(0.8)
      guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw SafetyError("Could not allocate the bitmap.")
      }
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
  }

  extension Render {
    /// BOLLARD_RENDER_SIZE=900x700 draws the panel at a size you dragged it to.
    static var panelSize: NSSize {
      let size =
        ProcessInfo.processInfo.environment["BOLLARD_RENDER_SIZE"].map {
          $0.split(separator: "x").compactMap { Double($0) }
        } ?? []
      return size.count == 2
        ? NSSize(width: size[0], height: size[1]) : NSSize(width: Theme.width, height: Theme.height)
    }
    /// Exercise the shipping window and its system material over a controlled, opaque background.
    static func captureGlass(store: Store, path: String, light: Bool) throws {
      guard let screen = NSScreen.screens.first, CGPreflightScreenCaptureAccess() else {
        throw SafetyError("Capturing a live panel requires screen capture access.")
      }
      let width = panelSize.width + 84
      let height = panelSize.height + 84
      let region = NSRect(
        x: screen.visibleFrame.maxX - width - 18,
        y: screen.visibleFrame.maxY - height - 12, width: width, height: height
      ).integral
      guard screen.visibleFrame.contains(region) else { throw SafetyError("Screen too small.") }
      let backdrop = NSPanel(
        contentRect: region, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      backdrop.level = .init(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
      backdrop.hidesOnDeactivate = false
      backdrop.isOpaque = true
      backdrop.backgroundColor = .windowBackgroundColor
      let image = NSImageView(frame: NSRect(origin: .zero, size: region.size))
      let wallpaper =
        ProcessInfo.processInfo.environment["BOLLARD_RENDER_BACKDROP"]
        ?? "/System/Library/Desktop Pictures/Mac Blue.heic"
      guard let background = NSImage(contentsOfFile: wallpaper) else {
        throw SafetyError("The rendering backdrop is unavailable.")
      }
      image.image = background
      image.wantsLayer = true
      image.layer?.contentsGravity = .resizeAspectFill
      image.layer?.contents = image.image
      image.imageScaling = .scaleAxesIndependently
      backdrop.contentView = image
      let panel = MenuPanel(
        contentRect: region.insetBy(dx: 42, dy: 42),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.configure(store: store)
      panel.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
      panel.setFrame(region.insetBy(dx: 42, dy: 42), display: true)
      backdrop.ignoresMouseEvents = true
      panel.ignoresMouseEvents = true
      defer {
        panel.orderOut(nil)
        backdrop.orderOut(nil)
      }
      backdrop.orderFrontRegardless()
      panel.orderFrontRegardless()
      panel.contentView?.layoutSubtreeIfNeeded()
      panel.display()
      CATransaction.flush()
      RunLoop.main.run(until: Date().addingTimeInterval(store.showCaptures ? 1.4 : 0.9))
      guard backdrop.isVisible, backdrop.frame == region, panel.isVisible, panel.windowNumber > 0
      else {
        throw SafetyError("No visible panel.")
      }
      let shot = Process()
      shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      // Capture only our own window, even if a different Space is visible or another app moves.
      shot.arguments = ["-x", "-o", "-l\(panel.windowNumber)", path]
      try shot.run()
      shot.waitUntilExit()
      guard shot.terminationStatus == 0,
        let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
        let bitmap = NSBitmapImageRep(data: data),
        let center = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2),
        center.alphaComponent > 0
      else { throw SafetyError("Could not capture glass.") }
    }

    /// Captures the screenshot gallery window for the first project, as the site's viewer reference.
    static func captureGallery(store: Store, path: String, light: Bool) throws {
      guard CGPreflightScreenCaptureAccess() else {
        throw SafetyError("Capturing a window requires screen capture access.")
      }
      guard let group = store.captureGroups.first else {
        throw SafetyError("Set BOLLARD_RENDER_CAPTURES with --previews.")
      }
      GalleryWindow.show(group, store: store, following: false)
      guard let window = GalleryWindow.open[group.id]?.window else {
        throw SafetyError("No gallery window.")
      }
      defer { window.close() }
      window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
      window.setContentSize(NSSize(width: 1120, height: 820))
      window.center()
      window.orderFrontRegardless()
      RunLoop.main.run(until: Date().addingTimeInterval(1.6))
      let shot = Process()
      shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      shot.arguments = ["-x", "-l\(window.windowNumber)", path]
      try shot.run()
      shot.waitUntilExit()
      guard shot.terminationStatus == 0 else { throw SafetyError("Could not capture the gallery.") }
    }

    /// Draws the menu bar item with every readout on, from live figures, on a dark and a light bar.
    static func bar(to path: String) throws {
      _ = NSApplication.shared
      let sampler = SystemSampler()
      let scan = try BollardCore.Scanner().scan(apps: openApplications())
      RunLoop.main.run(until: Date().addingTimeInterval(1))
      let servers = scan.workloads.filter { $0.section == .servers }
      let size = NSSize(width: 420, height: 24)
      let image = NSImage(size: NSSize(width: size.width, height: size.height * 2))
      image.lockFocus()
      for (row, name) in [NSAppearance.Name.darkAqua, .aqua].enumerated() {
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
          let title = MenuBar.title(
            Set(Readout.allCases), servers: max(servers.count, 2), exposed: false,
            agents: scan.workloads.filter { $0.section == .agents }.count, system: sampler.sample())
          let origin = NSPoint(x: 0, y: Double(row) * size.height)
          (row == 0 ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
          NSRect(origin: origin, size: size).fill()
          if let icon = AppDelegate.menuBarIcon {
            icon.draw(in: NSRect(x: 8, y: origin.y + 3, width: 18, height: 18))
          }
          title.draw(at: NSPoint(x: 28, y: origin.y + (size.height - title.size().height) / 2))
        }
      }
      image.unlockFocus()
      guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else {
        throw SafetyError("Could not draw the menu bar.")
      }
      try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
  }

  /// Development aid, debug builds only: flings the open panel's list like a trackpad, with
  /// gesture and momentum phases, and counts the display frames that came late. A display link
  /// paces the events, so a frame the main thread could not produce in time shows up as a skipped
  /// vsync. `BOLLARD_SCROLL_PAGE` picks a page (Activity, Projects, Sessions, Review, CPU,
  /// Memory). `swift run Bollard --show --scrolltest`
  @MainActor final class ScrollTest: NSObject {
    private let scroll: NSScrollView
    private let seconds: Double
    private var link: CADisplayLink?
    private var started: CFTimeInterval = 0
    private var previous: CFTimeInterval = 0
    private var intervals: [Double] = []
    private var late: [String] = []
    private var period: Double = 1 / 120
    /// Main-thread CPU time between display frames. Wall-clock gaps also count time the system
    /// gave to other processes; this counts only Bollard's own work.
    private var cpu: [Double] = []
    private var lastCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    private var times: [Double] = []

    init(in window: NSWindow, store: Store, seconds: Double = 8) {
      // Pinned, so a click elsewhere on the Mac during the run doesn't close the panel.
      store.pinned = true
      RunLoop.main.run(until: Date().addingTimeInterval(0.5))
      // BOLLARD_FLIP alternates Activity and the chosen page and reports each switch's cost.
      if let page = ProcessInfo.processInfo.environment["BOLLARD_FLIP"].flatMap(Page.init) {
        var costs: [Double] = []
        for i in 0..<30 {
          let begin = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
          store.page = i % 2 == 0 ? page : .activity
          window.contentView?.layoutSubtreeIfNeeded()
          window.displayIfNeeded()
          CATransaction.flush()
          costs.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - begin) / 1e6)
          RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        print("switch ms", costs.map { String(format: "%.1f", $0) }.joined(separator: " "))
        exit(0)
      }
      // How long the page takes to appear: the update, layout and drawing of its first frame.
      let switchStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      switch ProcessInfo.processInfo.environment["BOLLARD_SCROLL_PAGE"] {
      case "Projects": store.page = .projects
      case "Sessions": store.page = .sessions
      case "Review": store.page = .review
      case "CPU": store.metric = .cpu
      case "Memory": store.metric = .memory
      case "CPU processes":
        store.metric = .cpu
        store.byProcess = true
      default: break
      }
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      CATransaction.flush()
      let switchCost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - switchStart) / 1e6
      self.seconds = seconds
      // The list, not the row of filter pills: the scroll view with the tallest content.
      func all(_ view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(all)
      }
      // Give the page a moment to build before picking its list.
      RunLoop.main.run(until: Date().addingTimeInterval(1.5))
      let shown = (window.contentView.map(all) ?? []).filter({
        !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.height > 100
      })
      guard
        let scroll = shown.max(by: {
          ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        })
      else {
        print("no scroll view")
        exit(1)
      }
      self.scroll = scroll
      super.init()
      func layers(_ layer: CALayer) -> Int { 1 + (layer.sublayers ?? []).map(layers).reduce(0, +) }
      func views(_ view: NSView) -> Int { 1 + view.subviews.map(views).reduce(0, +) }
      print(String(format: "page switch %.1f ms", switchCost))
      print(
        "layers \(window.contentView?.layer.map(layers) ?? 0) · views \(window.contentView.map(views) ?? 0) · list \(Int(scroll.documentView?.frame.height ?? 0)) pt"
      )
      fflush(stdout)
      // The screen's link keeps firing whatever happens to the views inside the panel.
      link = (window.screen ?? NSScreen.main)?.displayLink(
        target: self, selector: #selector(frame(_:)))
      link?.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
      link?.add(to: .main, forMode: .common)
    }

    /// One wheel event, as a trackpad sends it.
    private func wheel(_ delta: Double, phase: NSEvent.Phase, momentum: NSEvent.Phase) {
      guard
        let event = CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
          wheel1: Int32(delta.rounded()),
          wheel2: 0, wheel3: 0)
      else { return }
      event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: delta)
      event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: delta)
      event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
      event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
      if let window = scroll.window {
        let point = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        event.location = CGPoint(
          x: window.frame.minX + point.x,
          y: (NSScreen.screens.first?.frame.height ?? 0) - (window.frame.minY + point.y))
      }
      if let ns = NSEvent(cgEvent: event) { scroll.scrollWheel(with: ns) }
    }

    @objc private func frame(_ link: CADisplayLink) {
      if started == 0 {
        started = link.timestamp
        previous = link.timestamp
        period = link.duration > 0 ? link.duration : period
        lastCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        return
      }
      let interval = link.timestamp - previous
      previous = link.timestamp
      intervals.append(interval)
      let now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      cpu.append(Double(now - lastCPU) / 1e9)
      times.append(link.timestamp - started)
      lastCPU = now
      let elapsed = link.timestamp - started
      if interval > period * 1.5 {
        late.append(String(format: "%.1f ms at %.2f s", interval * 1000, elapsed))
      }
      // A 1.6 s cycle: a drag down, a momentum glide, then the same back up. Speeds up to
      // 3000 pt/s are a brisk two-finger flick.
      let cycle = elapsed.truncatingRemainder(dividingBy: 1.6)
      let direction: Double = elapsed.truncatingRemainder(dividingBy: 3.2) < 1.6 ? -1 : 1
      let step = interval * 3000 * direction
      switch cycle {
      case ..<(interval * 1.01): wheel(step, phase: .began, momentum: [])
      case ..<0.5: wheel(step, phase: .changed, momentum: [])
      case ..<(0.5 + interval * 1.01): wheel(0, phase: .ended, momentum: [])
      case ..<(0.5 + 2 * interval * 1.01): wheel(step, phase: [], momentum: .began)
      case ..<1.4:
        wheel(step * max(0.05, 1 - (cycle - 0.5) / 0.9), phase: [], momentum: .changed)
      case ..<(1.4 + interval * 1.01): wheel(0, phase: [], momentum: .ended)
      default: break
      }
      guard elapsed > seconds else { return }
      link.invalidate()
      let sorted = intervals.sorted()
      let expected = elapsed / period
      let skipped = intervals.reduce(0) { $0 + max(0, ($1 / period).rounded() - 1) }
      let busy = cpu.sorted()
      // A frame whose main-thread work alone overran the frame budget is Bollard's to fix.
      let over = cpu.filter { $0 > period }.count
      print(
        String(
          format:
            "%.0f Hz · frames %d of %.0f · skipped vsyncs %.0f (%.1f%%) · p99 %.2f ms · worst %.1f ms · main CPU per frame median %.2f p99 %.2f max %.2f ms · over budget %d",
          1 / period, intervals.count, expected, skipped, skipped / expected * 100,
          sorted[Int(Double(sorted.count) * 0.99)] * 1000, (sorted.last ?? 0) * 1000,
          busy[busy.count / 2] * 1000, busy[Int(Double(busy.count) * 0.99)] * 1000,
          (busy.last ?? 0) * 1000, over))
      let heavy = cpu.enumerated().filter { $0.element > period }.map {
        String(format: "%.1f ms at %.2f s", $0.element * 1000, times[$0.offset])
      }
      print("late: " + late.prefix(20).joined(separator: ", "))
      print("over budget: " + heavy.prefix(20).joined(separator: ", "))
      exit(0)
    }
  }
#endif
