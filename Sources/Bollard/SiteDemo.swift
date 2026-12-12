#if DEBUG
  import BollardCore
  import Foundation

  /// One fictional workspace for all the website's native panel screenshots.
  @MainActor enum SiteDemo {
    static func install(_ store: Store) {
      precondition(isHarness && store.scan == nil && store.history.recent.isEmpty)
      // The panel's async tasks read the shelf, captures and running processes only while visible.
      store.visible = false
      store.readouts = [.servers]
      store.showStats = true
      store.showCaptures = false
      store.captures = []
      store.collapsed = ["Agent commands", "Apps", "System & tools", "Recent"]
      store.sort = .memory
      let now = Date()
      func ago(_ minutes: Int) -> Date { now.addingTimeInterval(-Double(minutes * 60 + 10)) }
      func folder(_ project: String) -> String { "/Users/demo/Projects/" + project }
      func id(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "79045F31-8FA2-4A26-80B1-%012d", n))!
      }

      let cpu: [Double] = [
        14, 17, 15, 21, 33, 25, 27, 38, 64, 51, 42, 59, 40, 23, 18, 19, 16, 29, 34, 26, 19,
        22, 38, 46, 70, 56, 38, 44, 37, 22, 18, 17, 27, 31, 24,
      ]
      let traffic: [Double] = [
        3, 5, 3, 4, 17, 8, 4, 3, 4, 15, 22, 16, 5, 9, 3, 2, 4, 13, 7, 5, 20, 33, 28, 12, 8,
        11, 6, 4, 5, 13, 19, 9, 4, 7, 10,
      ]
      let memory: [Double] = [
        10.1, 10.2, 10.3, 10.6, 10.8, 11.6, 11.9, 12, 12.2, 12.9, 13.1, 13.4, 13.4, 13.5,
        13.5, 13.6, 12.5, 12.4, 12.4, 12.6, 12.8, 13.2, 13.9, 14.5, 14.9, 15.1, 15, 14.9,
        14.1, 13.9, 13.8, 13.9, 13.7, 13.5, 13.4,
      ]
      store.samples = cpu.indices.map { i in
        DemoSamples.system(
          cpu: cpu[i], used: UInt64(memory[i] * 1e9), received: traffic[i] * 240_000,
          sent: traffic[i] * 32_000)
      }

      func process(
        _ pid: Int32, _ project: String, _ args: [String], parent: Int32 = 1,
        minutes: Int, mb: UInt64, cpu: Double, thread: UUID? = nil
      ) -> Proc {
        var p = Proc(
          pid: pid, parent: parent, start: UInt64(ago(minutes).timeIntervalSince1970 * 1e6),
          parentUnique: UInt64(parent), path: "/opt/tools/" + args[0], cwd: folder(project),
          args: args, memory: mb * 1_000_000)
        p.codexThread = thread
        p.cpu = cpu
        p.resident = p.memory
        p.threadCount = cpu >= 10 ? 16 : 6
        p.runnableThreads = cpu >= 1 ? 1 : 0
        for offset in stride(from: min(minutes * 60, 240), through: 0, by: -30) {
          p.activity.record(
            cpu: cpu, threads: p.threadCount, memory: p.memory,
            at: now.addingTimeInterval(-Double(offset)))
        }
        return p
      }

      func job(
        _ p: Proc, _ kind: Kind, _ lane: Lane, _ origin: String, port: Int? = nil,
        name: String? = nil, branch: String? = nil, helpers: [Proc] = [], blocked: String? = nil
      ) -> Workload {
        let project = URL(fileURLWithPath: p.cwd).lastPathComponent
        let detail = lane == .agents ? "\(helpers.count) tools" : p.program.summary
        var row = Workload(
          root: p, members: [p] + helpers, excluded: [], kind: kind, name: name ?? project,
          detail: detail, listeners: port.map { [Listener(port: $0, pid: p.pid)] } ?? [],
          provenance: origin, origin: origin, orphan: false, section: lane, cautions: [],
          blocked: blocked, launchdLabel: nil)
        row.projectDirectory = p.cwd
        row.branch = branch
        let load = row.cpu
        let bytes = row.memory
        row.history = cpu.indices.map { i in
          DemoSamples.sample(
            cpu: load * cpu[i] / 24, memory: UInt64(Double(bytes) * memory[i] / 13.4))
        }
        return row
      }

      let atlas = "Atlas Studio"
      let orbit = "Orbit"
      let notebook = "Notebook"
      let host = process(921001, "Codex", ["codex", "app-server"], minutes: 115, mb: 262, cpu: 3.2)
      let tools = [
        process(
          921002, atlas, ["playwright-mcp"], parent: host.pid, minutes: 28, mb: 138, cpu: 1.8,
          thread: id(1)),
        process(
          921003, atlas, ["node_repl"], parent: host.pid, minutes: 24, mb: 84, cpu: 0.1,
          thread: id(2)),
        process(
          921004, orbit, ["bollard", "--mcp"], parent: host.pid, minutes: 49, mb: 32, cpu: 0.1,
          thread: id(3)),
      ]
      let codex = job(
        host, Kind(name: "Codex", icon: "sparkles"), .agents, "Codex", name: "Codex app server",
        helpers: tools, blocked: "Shared Codex service")
      let writer = process(921010, notebook, ["claude"], minutes: 62, mb: 312, cpu: 5.2)
      let writerTools = [
        process(
          921011, notebook, ["bollard", "--mcp"], parent: writer.pid, minutes: 58, mb: 28, cpu: 0.1),
        process(
          921012, notebook, ["chrome-devtools-mcp"], parent: writer.pid, minutes: 33, mb: 91,
          cpu: 1.5),
      ]
      var claude = job(
        writer, Kind(name: "Claude Code", icon: "sparkles"), .agents, "Terminal",
        helpers: writerTools)
      claude.session = DemoSamples.session(
        id: id(6), name: "Organize the component library", date: now)
      store.claudeLinks = [
        id(6): ClaudeDesktopLink(
          id: "local_" + id(6).uuidString.lowercased(), title: "Organize the component library")!
      ]

      let gallery = job(
        process(
          921101, atlas, ["node", "./node_modules/.bin/vite", "--port", "5173"],
          parent: host.pid, minutes: 19, mb: 486, cpu: 8.3, thread: id(1)),
        Kind(name: "Vite", icon: "bolt", web: true), .servers, "Codex", port: 5173,
        branch: "gallery")
      let checkout = job(
        process(
          921102, orbit, ["node", "./node_modules/.bin/next", "dev"],
          parent: host.pid, minutes: 42, mb: 378, cpu: 4.1, thread: id(3)),
        Kind(name: "Next.js", icon: "globe", web: true), .servers, "Codex", port: 3000)
      let library = job(
        process(
          921103, notebook, ["node", "./node_modules/.bin/storybook", "dev"],
          parent: writer.pid, minutes: 27, mb: 286, cpu: 1.9),
        Kind(name: "Storybook", icon: "book.closed", web: true), .servers, "Claude Code", port: 6006
      )
      let database = job(
        process(921104, orbit, ["postgres"], parent: 921900, minutes: 185, mb: 168, cpu: 0.3),
        Kind(name: "PostgreSQL", icon: "cylinder.split.1x2"), .servers, "Terminal", port: 5432)
      store.history.rename(database, to: "Orbit database")
      var possible = Kind(name: "Node.js", icon: "network", web: true)
      possible.inferredWeb = true
      let relay = job(
        process(
          921105, "Relay", ["node", "events.mjs"], parent: 921900, minutes: 56, mb: 72, cpu: 0.1),
        possible, .servers, "Terminal", port: 8080)
      let export = job(
        process(
          921201, atlas, ["python3", "thumbnails.py"], parent: host.pid, minutes: 7,
          mb: 348, cpu: 63.2, thread: id(2)),
        Kind(name: "Python", icon: "terminal"), .commands, "Codex", branch: "gallery")
      let sync = job(
        process(921202, notebook, ["python3", "sync_notes.py"], minutes: 122, mb: 126, cpu: 0.2),
        Kind(name: "Python", icon: "terminal"), .background, "Terminal")
      var helper = job(
        process(921203, "Sketchpad", ["playwright-mcp"], minutes: 52, mb: 114, cpu: 0),
        Kind(name: "MCP server", icon: "puzzlepiece.extension"), .background, "Codex")
      helper.orphan = true
      helper.formerAgent = Identity(
        pid: 921204, start: UInt64(ago(55).timeIntervalSince1970 * 1e6),
        unique: 921204, version: 1)
      helper.formerAgentName = "Codex"
      helper.detachedSince = ago(5)
      let editor = job(
        process(921301, "Canvas", ["Canvas"], minutes: 92, mb: 842, cpu: 6.7),
        Kind(name: "Application", icon: "paintpalette"), .apps, "Finder",
        blocked: "Open application")
      let audio = job(
        process(921302, "Core Audio", ["coreaudiod"], minutes: 270, mb: 44, cpu: 1.2),
        Kind(name: "System", icon: "waveform"), .system, "macOS", blocked: "System service")

      store.scan = DemoSamples.scan(
        [
          gallery, checkout, library, database, relay, sync, helper, codex, claude, export, editor,
          audio,
        ],
        browsers: [5173: ["Safari"], 3000: ["WebKit"], 6006: ["Chrome"]], at: now)
      store.shelf = [
        DemoSamples.preview(
          id: id(7), title: "Gallery · Mobile layout",
          url: URL(string: "http://localhost:5173/gallery")!, date: ago(4))
      ]
      store.agentVisits = [
        DemoSamples.agentVisit(
          URL(string: "http://localhost:3000/checkout")!, date: ago(6), project: orbit,
          agent: "Codex")
      ]
      store.updateConversations([
        CodexSession(
          id: id(1), host: host.identity, name: "Build the photo gallery",
          directory: folder(atlas), status: .running, updated: ago(1)),
        CodexSession(
          id: id(2), host: host.identity, parent: id(1), name: "Optimize thumbnails",
          role: "worker", directory: folder(atlas), status: .running, updated: ago(2)),
        CodexSession(
          id: id(3), host: host.identity, name: "Simplify the checkout flow",
          directory: folder(orbit), status: .running, updated: ago(6)),
        CodexSession(
          id: id(4), host: host.identity, name: "Check keyboard navigation",
          directory: folder(atlas), status: .completed, updated: ago(17)),
        CodexSession(
          id: id(5), host: host.identity, name: "Update the event schema",
          directory: folder("Relay"), status: .completed, updated: ago(32)),
      ])
      installReadings(store)
    }

    static func installReadings(_ store: Store) {
      store.readings = Store.ranked(
        DemoSamples.readings(store.all), memory: store.metric == .memory)
    }
  }
#endif
