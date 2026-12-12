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
      window.setContentSize(NSSize(width: Theme.width, height: Theme.height))
      spin(0.5)
      guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw SafetyError("Could not allocate the bitmap.")
      }
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
  }

  extension Render {
    /// Exercise the shipping window and its system material over a controlled, opaque background.
    static func captureGlass(store: Store, path: String, light: Bool) throws {
      guard let screen = NSScreen.screens.first, CGPreflightScreenCaptureAccess() else {
        throw SafetyError("Capturing a live panel requires screen capture access.")
      }
      let width = Theme.width + 84
      let height = Theme.height + 84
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

  /// Development aid, debug builds only: scrolls the open panel's list end to end for a few
  /// seconds and reports how late each frame's turn on the main thread came. A late turn is a
  /// dropped frame. `swift run Bollard --show --scrolltest`
  @MainActor final class ScrollTest {
    private var gaps: [Double] = []
    private var hitches: [String] = []
    private var last = CACurrentMediaTime()
    private let started = CACurrentMediaTime()
    private var timer: Timer?
    init(in window: NSWindow, seconds: Double = 6) {
      // The list, not the row of filter pills: the scroll view with the tallest content.
      func all(_ view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(all)
      }
      let lists = window.contentView.map(all) ?? []
      guard
        let scroll = lists.max(by: {
          ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        }),
        let document = scroll.documentView
      else {
        print("no scroll view")
        exit(1)
      }
      let clip = scroll.contentView
      func layers(_ layer: CALayer) -> Int { 1 + (layer.sublayers ?? []).map(layers).reduce(0, +) }
      func views(_ view: NSView) -> Int { 1 + view.subviews.map(views).reduce(0, +) }
      print(
        "layers \(window.contentView?.layer.map(layers) ?? 0) · views \(window.contentView.map(views) ?? 0)"
      )
      timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          let now = CACurrentMediaTime()
          self.gaps.append((now - self.last) * 1000)
          if now - self.last > 0.025 {
            self.hitches.append(
              String(format: "%.0f ms at %.1f s", (now - self.last) * 1000, now - self.started))
          }
          self.last = now
          let travel = max(1, document.frame.height - clip.bounds.height)
          let phase = (now - self.started).truncatingRemainder(dividingBy: 2) / 2
          clip.scroll(to: NSPoint(x: 0, y: travel * (phase < 0.5 ? phase * 2 : 2 - phase * 2)))
          scroll.reflectScrolledClipView(clip)
          if now - self.started > seconds {
            let sorted = self.gaps.sorted()
            print(
              String(
                format:
                  "frames %d · median %.1f ms · p95 %.1f ms · worst %.1f ms · over 25 ms: %d · list %.0f pt",
                sorted.count, sorted[sorted.count / 2], sorted[Int(Double(sorted.count) * 0.95)],
                sorted.last ?? 0, sorted.filter { $0 > 25 }.count, document.frame.height))
            print("hitches: " + self.hitches.joined(separator: ", "))
            exit(0)
          }
        }
      }
    }
  }
#endif
