#if DEBUG
  import AppKit
  import BollardCore
  import SwiftUI
  import WebKit

  /// Launch with --check-ui on a logged-in Mac. Synthetic rows never receive a signal.
  @MainActor enum UIGates {
    static func check(_ condition: Bool, _ message: String, line: Int = #line) throws {
      if !condition { throw SafetyError("UI check \(line) failed: \(message)") }
    }

    static func wait(_ message: String, for condition: () -> Bool) async throws {
      let deadline = Date().addingTimeInterval(22)
      while !condition() {
        guard Date() < deadline else { throw SafetyError("UI check timed out: \(message)") }
        try await Task.sleep(for: .milliseconds(65))
      }
    }

    static func launchChecks() throws {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: folder) }
      let script = folder.appendingPathComponent("server's copy.py")
      try Data().write(to: script)
      let args = ["python3", script.lastPathComponent]
      try Launcher.validate(directory: folder.path, executable: "/usr/bin/python3", arguments: args)
      try Launcher.validate(
        directory: folder.path, executable: "/usr/bin/python3",
        arguments: ["python3", "-m", "http.server"])
      try check(
        Program(base: "php", comm: "php", args: ["php", "-S", "localhost:8000", "-t", "www"]).script
          == nil,
        "PHP’s server address is not a script")
      func refused(_ directory: String, _ path: String, _ argv: [String]) -> Bool {
        do {
          try Launcher.validate(directory: directory, executable: path, arguments: argv)
          return false
        } catch { return true }
      }
      try check(
        refused(script.path, "/usr/bin/python3", args), "a file cannot replace the project folder")
      try check(refused(folder.path, folder.path, args), "a directory cannot replace a binary")
      try check(
        refused(folder.path, "/usr/bin/python3", ["python3", "."]),
        "a folder cannot replace the script")
      try check(
        refused(folder.path, "/usr/bin/python3", ["python3", "-c", "pass"]),
        "private commands are not staged")
      try FileManager.default.removeItem(at: script)
      try check(refused(folder.path, "/usr/bin/python3", args), "deleted script prevents a restart")
    }

    static func run() async throws {
      AppDelegate.installMenu()
      try launchChecks()
      try conversationChecks()
      try zoomChecks()
      try columnChecks()
      try check(
        NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] }.contains {
          $0.keyEquivalent == "w"
        } == true, "native close shortcut")
      let store = Store()
      let frame = NSRect(x: 0, y: 0, width: Theme.width, height: Theme.height)
      let window = MenuPanel(
        contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      window.configure(store: store)
      window.setFrame(frame, display: true)
      window.contentView?.layoutSubtreeIfNeeded()
      try check(
        window.contentView is NSGlassEffectView && window.canBecomeKey && !window.canBecomeMain,
        "native menu panel")
      try check(window.frame.size == frame.size, "layout stays inside the panel")
      func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeated: Bool = false) -> Bool
      {
        guard
          let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: repeated, keyCode: code)
        else { return false }
        return store.handle(event)
      }

      func sample(_ pid: Int32, _ script: String, _ port: Int = 0) -> Workload {
        let p = Proc(
          pid: pid, parent: 1, path: "/opt/tools/node", cwd: "/tmp/Atlas", args: ["node", script],
          memory: 234_000_000)
        return Workload(
          root: p, members: [p], excluded: [],
          kind: Kind(name: "Node.js", icon: "terminal", web: true),
          name: "Atlas", detail: script,
          listeners: port > 0 ? [Listener(port: port, pid: pid)] : [],
          provenance: "Codex", origin: "Codex", orphan: false,
          section: port > 0 ? .servers : .background,
          cautions: [], blocked: nil, launchdLabel: nil)
      }
      func install(_ rows: [Workload]) {
        store.scan = Scan(
          workloads: rows, listeners: rows.flatMap(\.listeners), count: rows.count, duration: 0.01,
          date: Date())
      }
      let server = sample(911001, "server.mjs", 3244)
      let preview = sample(911002, "preview.mjs", 3245)
      var busy = sample(911003, "worker.mjs")
      busy.orphan = true
      var host = sample(911004, "app-server")
      host.root = Proc(
        pid: 911004, parent: 1, path: "/opt/tools/codex", args: ["codex", "app-server"])
      host.members = [host.root]
      host.kind = Kind(name: "Codex", icon: "sparkles")
      host.section = .agents
      host.name = "Codex app server"
      host.blocked = "Shared host"
      let rows = [server, preview, busy, host]
      var pressured = host
      pressured.members[0].threadCount = ThreadCounts.busyThreshold + 5
      pressured.members[0].runnableThreads = ThreadCounts.busyThreshold
      install([server, pressured])
      try check(
        store.threadSurge?.owner == host.id, "a runnable cluster is attributed to its own host")
      install(rows)
      try check(store.threadSurge?.owner == host.id, "a recent spike survives a return to idle")
      install([server, preview])
      try check(store.threadSurge == nil, "a closed host cannot retain a stale spike")
      install(rows)
      store.collapsed = []
      store.sort = .port
      try check(
        key(125) && store.selected == server.id && store.inspecting == nil,
        "first down focuses a row")
      try check(key(125) && store.selected == preview.id, "down advances without opening")
      try check(key(34, .command) && store.inspecting == preview.id, "inspect shortcut")
      try check(
        store.escape() && store.inspecting == nil && store.selected == preview.id,
        "Escape returns to the list")
      store.arm(preview, .terminate)
      try check(
        key(51, .command, repeated: true) && store.acting.isEmpty && store.armed != nil,
        "key repeat cannot confirm")
      try check(store.escape() && store.armed == nil, "Escape disarms")
      store.request(.restart, for: preview)
      try check(
        store.pendingAction != nil && store.acting.isEmpty && store.escape(),
        "restart requires confirmation")
      store.request(.process(preview.root, .kill), for: preview)
      try check(
        store.pendingAction != nil && store.acting.isEmpty && store.escape(),
        "subprocess force quit requires confirmation")
      store.request(.restart, for: preview)
      install([server, host])
      store.confirmAction()
      try check(
        store.acting.isEmpty && store.pendingAction == nil
          && store.notice?.contains("changed") == true, "a vanished job is never restarted")
      install(rows)
      store.back()
      store.search = ":3244"
      try check(
        store.selected == nil && store.queriedPort == 3244
          && store.visibleRows.map(\.id) == [server.id],
        "only exact ports are selected")
      store.search = "port:3244"
      try check(store.queriedPort == 3244, "qualified port shows a bind check")
      store.search = "pid:3244"
      try check(store.queriedPort == nil, "PIDs do not trigger bind checks")
      store.search = ":3244"
      store.togglePin(server)
      try check(
        !store.canMark(server) && !store.pinned(preview), "one script per pin, even in one folder")
      var wrapper = preview
      wrapper.members.append(server.root)
      try check(!store.canMark(wrapper), "a pinned child protects the wrapper")
      store.togglePin(server)
      store.beginRename(server)
      store.renameText = "Atlas web"
      store.commitRename(server)
      try check(
        store.name(server) == "Atlas web" && store.name(preview) == "Atlas",
        "aliases remain independent")
      store.back()
      store.history.remember(server)
      let sensitive = sample(911007, "--password=fixture")
      store.history.remember(sensitive)
      try check(
        store.history.recent.count == 1 && !sensitive.lead.canCopyCommand
          && (CLI.describe(sensitive)["command"] as? String) == "",
        "private command does not enter history or agent output")
      try check(
        store.history.inactive(in: [preview]).count == 1,
        "an unrelated running script cannot hide a recent server")
      store.select(host)
      store.arm(host, .kill)
      try check(
        store.armed == nil && store.acting.isEmpty, "protected host has no destructive shortcut")
      store.select(server)
      store.back()
      try check(
        store.inspecting == host.id && store.selected == host.id, "nested inspector back stack")
      try check(
        key(20, .command) && store.page == .sessions && store.search.isEmpty
          && store.inspecting == nil, "page shortcuts clear hidden selections")
      let first = CodexSession(
        id: UUID(), host: host.id, name: "Build Atlas", directory: "/tmp/Atlas", status: .completed)
      let child = CodexSession(
        id: UUID(), host: host.id, parent: first.id, name: "Layout", directory: first.directory,
        status: .running)
      store.updateConversations([first, child])
      try check(
        store.conversationGroups.count == 1 && store.conversationGroups[0].running == 1,
        "running child keeps its family visible")
      try check(
        key(125) && store.selectedThread == first.id && store.current == nil,
        "keyboard can target a conversation")
      store.activate()
      try check(
        store.conversation?.id == first.id && key(51, .command) && store.armed == nil,
        "chat records cannot receive a stop")
      store.focusedThread = child.id
      try check(
        !key(125) && key(35, .command) && store.current == nil,
        "hidden rows cannot be selected in a conversation")
      store.select(host)
      store.back()
      try check(
        store.conversation?.id == first.id && store.inspecting == nil
          && store.focusedThread == child.id, "return from shared host to the focused child")
      store.back()
      store.threadFilter = .settled
      try check(store.conversationGroups.first?.members == [first], "turn status filter")
      store.selectedThread = first.id
      store.updateConversations([
        CodexSession(
          id: first.id, host: host.id, name: first.name,
          directory: first.directory, status: .running)
      ])
      try check(
        store.selectedThread == nil && store.conversationGroups.isEmpty,
        "hidden conversation selection clears after status change")
      try check(key(23, .command) && store.page == .review, "Review shortcut")
      try check(store.autoCleanReady.isEmpty, "no verified leftovers disables Auto Clean")
      store.togglePin(server)
      store.select(server)
      store.arm(server, .kill)
      store.request(.process(server.root, .kill), for: server)
      try check(
        !store.canControl(server) && store.armed == nil && store.pendingAction == nil,
        "pinned Review entries are also inspect-only in details")
      store.togglePin(server)
      store.back()
      store.arm(server, .terminate)
      store.request(.process(server.root, .kill), for: server)
      try check(
        store.plan?.targets.map(\.id) == [server.id] && store.armed == nil
          && store.pendingAction == nil && !store.canControl(server),
        "Review requires a fresh checked plan even for a single job")
      try check(store.escape() && store.plan == nil, "cancel single-job review")
      store.prepare(rows, automatic: true)
      try check(
        store.plan == nil && store.notice != nil,
        "a missing parent alone cannot authorize automatic cleanup")
      store.prepare([server, host])
      guard let plan = store.plan else { throw SafetyError("Missing review") }
      try check(plan.targets.map(\.id) == [server.id], "review excludes the host")
      var grown = server
      grown.members.append(busy.root)
      try check(
        plan.validated(in: [grown], excluding: [], pinned: store.history.containsPin).isEmpty,
        "review refuses an unapproved descendant")
      try check(
        plan.validated(in: rows, excluding: [server.id], pinned: store.history.containsPin).isEmpty,
        "review rejects concurrent actions")
      try check(store.escape() && store.plan == nil, "cancel review")
      store.page = .activity
      store.metric = .cpu
      store.byProcess = true
      store.readings = try await Task.detached { try ProcessReading.snapshot() }.value
      store.search = String(getpid())
      try check(
        store.matchingProcesses.count == 1 && key(125) && store.processFocus?.pid == getpid(),
        "exact process PID search")
      store.activate()
      try check(
        store.processDetails?.pid == getpid() && key(51, .command) && store.armed == nil
          && !store.canControl(server), "per-process readings never offer a stop")
      try check(
        store.escape() && store.processDetails == nil && store.escape() && store.escape()
          && !store.showsProcesses && store.readings.isEmpty,
        "dismiss process details, search, then meter")
      try check(
        key(19, .command) && store.page == .previews && !store.escape(),
        "Previews shortcut and clean exit")
      store.page = .activity
      store.search = "old query"
      store.filter = "Codex"
      let focus = store.focusRequest
      try check(
        key(37, .command) && store.page == .previews && store.search.isEmpty && store.filter == nil
          && store.focusRequest > focus, "address shortcut focuses unfiltered previews")
      var tagged = server
      var secondary = preview
      tagged.t3 = T3Thread(
        id: "thread:overview", title: "Working preview", provider: "Codex",
        settledOverride: .settled, branch: "fix-route", environment: UUID())
      secondary.t3 = tagged.t3
      install([tagged, secondary])
      store.page = .sessions
      store.search = "working preview"
      let linked = store.groups(reasons: [:])
      try check(
        linked.count == 1 && linked.first?.rows.count == 2 && linked.first?.detail == "Settled",
        "active T3 previews survive conversation settlement in one group")
      var anonymous = store.scan!
      anonymous.clearConversationDetails()
      try check(
        anonymous.workloads.allSatisfy { $0.t3 == nil }, "hiding details also removes the T3 index")
      var queued = server
      queued.members[0].threadCount = 1000
      queued.members[0].runnableThreads = 500
      install([queued, preview])
      try check(
        store.threadPressure?.row.id == queued.id, "thread pressure points to the exact busy group")
      // Rows coming and going, however long their names, never resize the panel.
      window.orderFront(nil)
      var long = server
      long.name = String(repeating: "an-unbreakable-project-name-", count: 6)
      install(
        [long, preview, busy, host]
          + (1...40).map { sample(912000 + Int32($0), "job-\($0).mjs", 4000 + $0) })
      try await Task.sleep(for: .milliseconds(600))
      install([server])
      try await Task.sleep(for: .milliseconds(600))
      try check(window.frame.size == frame.size, "rows never resize the panel")
      window.orderOut(nil)
      window.contentView = nil
      print(
        "UI checks passed: native panel, keyboard, back stack, exact search, pins, aliases, history, conversations and reviewed scope"
      )
      try await checkGallery()
      try await checkWebKit()
      if flags.contains("--check-booted-device") {
        let existing = try await Task.detached {
          try BollardCore.Scanner().scan().workloads.compactMap(\.simulator)
        }.value
        guard existing.count == 1, let device = existing.first else {
          throw SafetyError("A live display check needs exactly one already booted Simulator.")
        }
        let image = try await SimulatorFrame.read(device)
        print("Verified a live Simulator frame at \(image.width) × \(image.height)")
      }
    }

    /// ⌘= ⌘− ⌘0 step the panel's size, and a scaled panel still lays out and takes clicks where
    /// it draws, including the AppKit search field inside it.
    private static func columnChecks() throws {
      try check(
        ListFlow.columns(room: 731, current: nil) == 1
          && ListFlow.columns(room: 732, current: nil) == 2
          && ListFlow.columns(room: 1104, current: nil) == 3, "columns of at least 360 points")
      try check(
        ListFlow.columns(room: 747, current: 1) == 1 && ListFlow.columns(room: 748, current: 1) == 2
          && ListFlow.columns(room: 717, current: 2) == 2
          && ListFlow.columns(room: 715, current: 2) == 1,
        "a count holds 16 points past its threshold")
      try check(
        ListFlow.split([100, 100, 100, 100], into: 2) == [0..<2, 2..<4]
          && ListFlow.split([100, 100, 100], into: 2) == [0..<2, 2..<3]
          && ListFlow.split([30, 10, 10, 10, 30, 10], into: 3) == [0..<2, 2..<4, 4..<6],
        "even contiguous columns, ties to the leading ones")
      func line(_ id: String, _ height: Double, unit: String? = nil, flow: TableLine.Flow = .piece)
        -> TableLine
      {
        TableLine(
          id: id, height: height, unit: unit, flow: flow, content: .view { AnyView(EmptyView()) })
      }
      let sections = [
        line("a", 28, unit: "A"), line("a1", 47, unit: "A"), line("a2", 47, unit: "A"),
        line("b", 28, unit: "B"), line("b1", 47, unit: "B"), line("c", 28, unit: "C"),
        line("c1", 47, unit: "C"),
      ]
      let flowed = ListFlow.place(sections, columns: 2, width: 800, inset: 9, gap: 1) { i, _ in
        sections[i].height ?? 0
      }
      let column = Dictionary(flowed.placed.map { ($0.key, $0.column) }, uniquingKeysWith: { $1 })
      try check(
        column["a"] == 0 && column["a1"] == 0 && column["a2"] == 0 && column["b"] == 1
          && column["b1"] == 1 && column["c"] == 1 && column["c1"] == 1,
        "a section's header and rows keep to one column, in order")
      let ranking =
        [line("head", 25, flow: .echo), line("span", 28, flow: .span)]
        + (0..<5).map { line("r\($0)", 40, flow: .ranked) }
      let ranked = ListFlow.place(ranking, columns: 3, width: 1200, inset: 9, gap: 1) { i, _ in
        ranking[i].height ?? 0
      }
      let at = Dictionary(ranked.placed.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
      try check(
        ["head", "head#1", "head#2"].allSatisfy { at[$0] != nil } && at["span"]?.column == -1
          && at["span"]?.frame.width == 1182 && at["r0"]?.column == 0 && at["r1"]?.column == 0
          && at["r2"]?.column == 1 && at["r4"]?.column == 2
          && at["r1"]!.frame.minY > at["r0"]!.frame.minY,
        "a ranking runs down each column under its repeated header")
      print("Column checks passed: thresholds, hysteresis, even splits, sections and rankings")
    }

    private static func zoomChecks() throws {
      let zoom = PanelZoom()
      func press(_ key: String, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
        guard
          let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
            keyCode: 0)
        else { return false }
        return zoom.handle(event)
      }
      try check(press("=") && zoom.level == 1.1, "⌘= zooms in")
      try check(press("+", [.command, .shift]) && zoom.level == 1.2, "⌘+ zooms in")
      try check(press("-") && press("-") && press("-") && zoom.level == 0.95, "⌘− zooms out")
      try check(press("0") && zoom.level == 1, "⌘0 restores the standard size")
      try check(
        !press("=", [.command, .option]) && !press("x") && !press("=", []) && zoom.level == 1,
        "other keys pass through")
      for _ in 0..<20 { _ = press("=") }
      try check(zoom.level == PanelZoom.levels.last, "zoom stops at the largest size")
      try check(
        zoom.fit(CGRect(x: 0, y: 0, width: 1512, height: 945)) == zoom.level,
        "a laptop screen fits the largest size")
      try check(
        zoom.fit(CGRect(x: 0, y: 0, width: 800, height: 500)) == 1,
        "a small screen gets the standard size, not a cropped zoom")
      for _ in 0..<20 { _ = press("-") }
      try check(zoom.fit(CGRect(x: 0, y: 0, width: 800, height: 500)) == 0.75, "small stays small")

      func field(at scale: Double) throws -> (frame: NSRect, hit: Bool) {
        zoom.applied = scale
        let size = NSSize(width: Theme.width * scale, height: Theme.height * scale)
        let window = MenuPanel(
          contentRect: NSRect(origin: .zero, size: size),
          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.configure(store: Store(), zoom: zoom)
        window.setFrame(NSRect(origin: .zero, size: size), display: true)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        guard let content = window.contentView,
          let search = all(content).first(where: { $0 is NSTextField })
        else { throw SafetyError("Zoom checks: no search field at \(scale)×.") }
        // AppKit rounds window frames to whole points.
        try check(
          abs(window.frame.width - size.width) < 1 && abs(window.frame.height - size.height) < 1,
          "the panel keeps the size Bollard gives it")
        let frame = search.convert(search.bounds, to: nil)
        let hit = content.hitTest(NSPoint(x: frame.midX, y: frame.midY))
        return (frame, hit.map { $0 === search || $0.isDescendant(of: search) } ?? false)
      }
      let standard = try field(at: 1)
      let large = try field(at: 1.3)
      try check(standard.hit && large.hit, "a click lands on the search field at any size")
      try check(
        abs(large.frame.width / standard.frame.width - 1.3) < 0.02
          && abs(large.frame.minX / standard.frame.minX - 1.3) < 0.02,
        "the search field scales with the panel")
      print("Zoom checks passed: shortcuts, limits, screen fit, scaled layout and hit testing")
    }

    private static func checkGallery() async throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bollard-gallery-\(UUID().uuidString)")
      let project = root.appendingPathComponent("Atlas")
      try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let data = Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
      )!
      for i in 1...2 { try data.write(to: project.appendingPathComponent("Capture-\(i).png")) }
      let store = Store()
      store.page = .previews
      store.showCaptures = true
      store.captures = ProjectCaptures.recent(root: root)
      guard let group = store.captureGroups.first, group.files.count == 2,
        let first = group.files.first
      else {
        throw SafetyError("Missing gallery fixture.")
      }
      let decoded = try await ScreenshotReader.shared.read(first, pixels: 340)
      try check(decoded.width > 0 && decoded.width <= 340, "thumbnail size")
      try check(
        try SimulatorFrame.decode(data).width == 1 && (try? SimulatorFrame.decode(Data())) == nil,
        "device preview accepts only decodable PNG frames")
      store.search = "Atlas"
      store.movePreview(1)
      try check(store.previewSelection == group.id, "keyboard selects the project strip")
      store.openSelectedPreview()
      guard let gallery = GalleryWindow.open[group.id] else {
        throw SafetyError("Gallery did not open.")
      }
      let window = gallery.window
      window.contentView?.layoutSubtreeIfNeeded()
      try check(
        window.contentView != nil && window.styleMask.contains(.resizable), "native gallery")
      try await wait("first gallery image") { window.subtitle.contains("1 of 2") }
      store.openSelectedPreview()
      try check(GalleryWindow.open[group.id] === gallery, "reuse the project gallery")
      window.close()
      try check(
        GalleryWindow.open[group.id] == nil && window.contentView == nil,
        "release the gallery on close")
      store.showCaptures = false
      try check(store.captures.isEmpty, "turning off captures clears in-memory results")
      var observed: [ProjectCapture] = []
      let watch = Task {
        try await ProjectCaptures.follow(first) { frames in observed = frames }
      }
      defer { watch.cancel() }
      try await wait("initial project watch") { observed.count == 2 }
      let latest = project.appendingPathComponent("Latest.png")
      try data.write(to: latest, options: .atomic)
      try await wait("new capture through a project event") {
        observed.count == 3
          && observed.first?.url.resolvingSymlinksInPath().path
            == latest.resolvingSymlinksInPath().path
      }
      let original = observed.first
      try data.write(to: latest, options: .atomic)
      try await wait("atomic replacement at the same path") {
        observed.first != original && observed.count == 3
      }
      watch.cancel()
      do { try await watch.value } catch is CancellationError {}
      print(
        "Gallery checks passed: thumbnail decode, project search, keyboard, window reuse and release"
      )
    }

    private static func checkWebKit() async throws {
      let sandbox = UUID().uuidString
      let previous = getenv("BOLLARD_PREVIEW_TEST_ID").map { String(cString: $0) }
      guard setenv("BOLLARD_PREVIEW_TEST_ID", sandbox, 1) == 0 else {
        throw SafetyError("Could not isolate the test shelf.")
      }
      let folder = try PreviewShelf.directory()
      guard folder.lastPathComponent == "bollard-preview-check-" + sandbox else {
        throw SafetyError("Unexpected test shelf location.")
      }
      defer {
        try? FileManager.default.removeItem(at: folder)
        if let previous {
          setenv("BOLLARD_PREVIEW_TEST_ID", previous, 1)
        } else {
          unsetenv("BOLLARD_PREVIEW_TEST_ID")
        }
      }
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "bollard-web-check-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let child = Process()
      let next = Process()
      defer {
        for process in [child, next] where process.isRunning {
          process.terminate()
          process.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: root)
      }
      let capturePath = ProcessInfo.processInfo.environment["BOLLARD_WINDOW_CAPTURE"]
      let page = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Tests/Fixtures/Atlas.html")
      try FileManager.default.copyItem(at: page, to: root.appendingPathComponent("atlas.html"))
      let fixture = """
        const page = require('fs').readFileSync('atlas.html');
        const second = require('http').createServer((req, res) => {
          require('fs').writeFileSync('escaped','true');
          res.end('unexpected request');
        });
        const server = require('http').createServer((req, res) => {
          if (req.url === '/away') {
            res.writeHead(302,{Location:'http://127.0.0.1:' + second.address().port + '/blocked'}); res.end(); return;
          }
          res.setHeader('Content-Type','text/html');
          res.end(page);
        });
        second.listen(0, '127.0.0.1', () =>
          server.listen(Number(process.argv[2]), '127.0.0.1', () => require('fs').writeFileSync('ready',String(server.address().port))));
        setTimeout(() => process.exit(0), 95000);
        """
      try fixture.write(
        to: root.appendingPathComponent("site.js"), atomically: true, encoding: .utf8)
      func start(_ process: Process, port: String) throws {
        process.currentDirectoryURL = root
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", "site.js", port]
        try process.run()
      }
      try start(child, port: capturePath != nil && Ports.isFree(5173) ? "5173" : "0")
      let ready = root.appendingPathComponent("ready")
      try await wait("disposable loopback site") {
        FileManager.default.fileExists(atPath: ready.path)
      }
      let port = try String(contentsOf: ready, encoding: .utf8)
      let pid = child.processIdentifier
      let scan = try await Task.detached { try BollardCore.Scanner().scan() }.value
      guard let w = scan.workloads.first(where: { $0.root.pid == pid }),
        let site = scan.sites.first(where: { $0.owner == w.id && $0.url.port == Int(port) }),
        w.stillServing(site.url)
      else { throw SafetyError("Fixture missing from Previews.") }
      let url = site.url
      let store = Store()
      store.scan = scan
      store.page = .previews
      store.search = ":" + String(port.dropLast())
      try check(
        !store.destinations.contains { $0.id == site.id },
        "short port fragments never match other ports")
      store.search = ":\(port)"
      try check(store.destinations.map(\.id) == [site.id], "preview lookup by port")
      store.search = "pid:\(pid) port:\(port)"
      try check(store.destinations.map(\.id) == [site.id], "preview search by process and port")
      for input in [
        "localhost:\(port)/test?token=redacted", "https://example.com:\(port)/",
        "http://[::1]:\(port)/", "http://127.0.0.2:\(port)/", "file:///tmp/no",
      ] {
        store.search = input
        try check(
          store.destinations.isEmpty,
          "a pasted address cannot change the site or expose credentials")
      }
      store.search = ":\(port)/test?theme=day#result"
      try check(
        store.destinations.first?.url.absoluteString
          == "http://localhost:\(port)/test?theme=day#result",
        "route shorthand preserves both query and hash")
      store.search = "127.0.0.1:\(port)/test?theme=day#result"
      guard let route = store.destinations.first?.url else {
        throw SafetyError("Missing pasted route.")
      }
      store.openSelectedPreview()
      try await wait("pasted local route") {
        SiteWindow.windows[route]?.location == route
          && SiteWindow.windows[route]?.web.title == "Atlas fixture"
      }
      SiteWindow.windows[route]?.window.close()
      try check(try PreviewShelf.list().isEmpty, "opening a pasted route did not save it")
      store.search = ":\(port)"
      store.openSelectedPreview()
      try await wait("private WebKit window") {
        SiteWindow.windows[url] != nil || store.notice != nil
      }
      guard let browser = SiteWindow.windows[url] else {
        throw SafetyError(store.notice ?? "Browser missing")
      }
      defer { browser.window.close() }
      try await wait("WebKit finished") {
        !browser.loading && (browser.failure != nil || browser.web.title == "Atlas fixture")
      }
      try check(
        browser.failure == nil && browser.web.title == "Atlas fixture"
          && !browser.web.configuration.websiteDataStore.isPersistent,
        "an isolated WebKit view loads the selected site (\(browser.failure ?? browser.web.title ?? "empty"))"
      )
      try await browser.web.evaluateJavaScript(
        "history.pushState(null, '', '/gallery#result'); true")
      try await wait("single page routing") {
        browser.location.path == "/gallery" && browser.location.fragment == "result"
          && browser.canGoBack
      }
      guard let server = PreviewServer(w, port: site.port) else {
        throw SafetyError("Missing server identity for the local fixture.")
      }
      if let path = capturePath {
        try await capture(browser.window, path: path)
      }
      try check(
        (browser.window.toolbar?.items.count ?? 0) >= 8,
        "native toolbar (\(browser.window.toolbar?.items.count ?? -1) items)"
      )
      SiteWindow.show(url, name: site.id, server: server)
      try check(
        SiteWindow.windows[url] === browser && browser.location.path == "/gallery"
          && browser.location.fragment == "result", "reopening the same job preserves SPA state")
      try check(
        browser.route("/project/2?q=day#result")?.path == "/project/2"
          && browser.route("https://example.com") == nil && browser.route("//elsewhere/") == nil
          && browser.route("file:///tmp/x") == nil && browser.route(#"\elsewhere"#) == nil
          && browser.route("http://x@localhost:" + port) == nil, "only same-origin local paths")
      await browser.saveLocation()
      let saved = try PreviewShelf.list()
      try check(saved.map(\.url) == [browser.location], "save the exact route to the private shelf")
      guard let bookmark = saved.first else { throw SafetyError("Missing WebKit bookmark.") }
      try check(
        try PreviewShelf.resolve(bookmark.id).server?.serving() == true,
        "a shared live route remembers its socket")
      browser.togglePin()
      try check(browser.window.level == .floating, "pin preview")
      browser.togglePin()
      try check(browser.window.level == .normal, "unpin preview")
      browser.web.goBack()
      try await wait("single page back") {
        browser.location.path != "/gallery" && browser.canGoForward
      }
      browser.width = .phone
      try await wait("390 point viewport") {
        browser.window.contentView?.layoutSubtreeIfNeeded()
        return browser.web.bounds.width == 390
      }
      if let path = capturePath {
        browser.web.goForward()
        try await wait("clean phone preview") {
          browser.location.path == "/gallery" && browser.notice == nil && !browser.loading
        }
        try await capture(browser.window, path: String(path.dropLast(4)) + "-phone.png")
      }
      browser.width = .tablet
      try await wait("tablet viewport") {
        browser.window.contentView?.layoutSubtreeIfNeeded()
        return browser.web.bounds.width == min(768, browser.window.contentLayoutRect.width)
      }
      browser.width = .full
      try await wait("full viewport") {
        browser.window.contentView?.layoutSubtreeIfNeeded()
        return browser.web.bounds.width > 390
      }
      browser.go("/test/child")
      try await wait("edited address") {
        browser.location.path == "/test/child" && !browser.loading
      }
      browser.home()
      try await wait("return home") { browser.location.path != "/test/child" && !browser.loading }
      browser.web.load(URLRequest(url: url.appendingPathComponent("away")))
      let escaped = root.appendingPathComponent("escaped").path
      try await wait("cross-origin redirect refused") {
        browser.failure != nil || FileManager.default.fileExists(atPath: escaped)
      }
      try check(
        !FileManager.default.fileExists(atPath: escaped),
        "a different local origin received a request")
      try check(
        browser.failure?.contains("leaves") == true,
        "redirect message (\(browser.failure ?? "empty"))")
      try check(
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") != nil,
        "Safari resolves")
      SiteWindow.show(url, name: site.id, server: server)
      try check(SiteWindow.windows[url] === browser, "same owner reuses the window")
      let shared = try PreviewShelf.record(url.absoluteString)
      guard let sharedServer = try PreviewShelf.resolve(shared.id).server else {
        throw SafetyError("Missing owner of a shared site.")
      }
      SiteWindow.show(url, name: "Shared copy", server: sharedServer)
      try check(
        SiteWindow.windows[url] === browser, "a share of the same live server preserves the window")
      child.terminate()
      child.waitUntilExit()
      try check(!w.stillServing(url), "dead preview link is rejected")
      let stillServing = await browser.verifyServer()
      try check(
        !stillServing && browser.replaced, "stale window blocks navigation")
      try check((try? PreviewShelf.resolve(bookmark.id)) == nil, "closed shared route is stale")
      let early = try PreviewShelf.record(url.appendingPathComponent("before").absoluteString)
      try FileManager.default.removeItem(at: ready)
      try start(next, port: port)
      try await wait("different server on the same local port") {
        FileManager.default.fileExists(atPath: ready.path)
      }
      try check(
        try PreviewShelf.resolve(early.id).server?.serving() == true,
        "a preview shared before startup opens its new server")
      try check(
        (try? PreviewShelf.resolve(bookmark.id)) == nil,
        "a stale link cannot open a different job on the original port")
      let republished = try PreviewShelf.record(bookmark.url.absoluteString)
      guard let newOwner = try PreviewShelf.resolve(republished.id).server, newOwner.serving()
      else { throw SafetyError("Re-sharing did not bind the new server.") }
      SiteWindow.show(url, name: site.id, server: newOwner)
      let replacement = SiteWindow.windows[url]
      try check(
        replacement != nil && replacement !== browser && browser.window.contentView == nil,
        "new owner gets a fresh WebKit session")
      replacement?.window.close()
      try check(SiteWindow.windows[url] == nil, "the preview was released")
      print(
        "Preview checks passed: isolated WebKit, native toolbar, three widths, pin, saved route, SPA reuse, off-origin refusal, Safari resolution, stale listener and port reuse"
      )
    }

    private static func capture(_ window: NSWindow, path: String) async throws {
      guard CGPreflightScreenCaptureAccess(), path.hasSuffix(".png") else {
        throw SafetyError("Cannot capture the preview window.")
      }
      window.ignoresMouseEvents = true
      window.orderFrontRegardless()
      defer { window.orderOut(nil) }
      try await Task.sleep(for: .milliseconds(500))
      let shot = Process()
      shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      shot.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
      try shot.run()
      shot.waitUntilExit()
      try check(shot.terminationStatus == 0, "could not capture the test window")
    }
  }
#endif
