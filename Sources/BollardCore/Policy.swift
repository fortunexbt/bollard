import Foundation

/// Decides what is shown and what may be signalled.
///
/// Discovery is by structure, not by a list of known programs. Every process of this user has a
/// role: part of macOS, part of an application, a coding agent, a terminal session, or none of
/// those. A process with none of those roles is the user's own work, and the tree it belongs to is
/// a workload whether or not Bollard recognises what it runs.
public enum Policy {
  static let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "nu"]
  private static let buildTools: Set<String> = [
    "swift-build", "swift-test", "swift-run", "swift-driver", "swift-frontend", "swiftc",
    "clang", "clang++", "xcodebuild", "xctest", "metal", "metallib", "ld", "ibtool",
  ]
  private static func isXcodeTool(_ p: Proc) -> Bool {
    buildTools.contains(p.base) && p.path.contains(".app/Contents/Developer/")
  }
  /// Coding agents by executable, module or package name.
  static let agents: [String: String] = [
    "claude": "Claude Code", "@anthropic-ai/claude-code": "Claude Code", "codex": "Codex",
    "@openai/codex": "Codex", "gemini": "Gemini CLI", "@google/gemini-cli": "Gemini CLI",
    "opencode": "OpenCode", "opencode-ai": "OpenCode", "aider": "Aider",
    "cursor-agent": "Cursor Agent", "hermes": "Hermes", "hermes.cli": "Hermes",
  ]
  static let sessions: Set<String> = [
    "tmux", "screen", "zellij", "login", "sshd", "sudo", "su", "launchd", "mosh-server", "script",
  ]
  private static let accountServices: Set<String> = [
    "ssh-agent", "gpg-agent", "gpg-agent.real", "keychain-access", "1password", "1password-cli",
  ]
  /// Full-screen and prompt programs. Hidden only while they hold a terminal's foreground, where
  /// they are something the user is looking at rather than something left running.
  static let interactive: Set<String> = [
    "vim", "nvim", "vi", "nano", "emacs", "hx", "micro", "less", "more", "man", "most", "bat",
    "htop", "top", "btop", "btm", "glances", "lazygit", "tig", "gitui", "fzf", "k9s", "lazydocker",
    "ranger", "nnn", "yazi", "mc", "psql", "mysql", "sqlite3", "redis-cli", "mongosh", "pgcli",
    "lldb", "gdb", "irb", "pry", "ipython", "bpython", "git", "gh",
  ]
  static let terminalApps = [
    "/Terminal.app/", "/iTerm.app/", "/Ghostty.app/", "/Warp.app/", "/ChatGPT.app/", "/Codex.app/",
    "/Visual Studio Code.app/", "/Zed.app/", "/Cursor.app/", "/Xcode.app/", "/Claude.app/",
    "/T3 Code.app/", "/T3 Code (Beta).app/", "/Simulator.app/",
  ]
  /// A workload with no socket has to live this long before it is listed, so one-shot commands
  /// never flicker through the panel.
  public static let settleTime: Double = 3

  /// Bollard's own ancestors: the shell, terminal or agent it was started from.
  static let ownAncestors: Set<Int32> = {
    let parents = Dictionary(
      (try? Native.table())?.map { ($0.pid, $0.ppid) } ?? [], uniquingKeysWith: { a, _ in a })
    var result = Set<Int32>()
    var pid = getppid()
    while pid > 1, result.insert(pid).inserted, let next = parents[pid] { pid = next }
    return result
  }()

  enum Role: Equatable {
    case system, session, user
    case app(String)
    case agent(String)
  }

  /// What a process's path and arguments say about it, worked out once per process.
  struct Traits: OptionSet, Sendable {
    let rawValue: UInt8
    /// Lives where macOS keeps its own executables.
    static let system = Traits(rawValue: 1)
    static let xpcService = Traits(rawValue: 2)
    static let terminalOrEditor = Traits(rawValue: 4)
    static let gameClient = Traits(rawValue: 8)
    /// The main executable of a desktop app can share its name with the agent it embeds.
    static let application = Traits(rawValue: 16)
    static let codexDesktop = Traits(rawValue: 32)
    static let simulator = Traits(rawValue: 64)
  }
  static func traits(path: String, args: [String], outerBundle: String?) -> Traits {
    var traits: Traits = []
    if ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains(where: {
      path.hasPrefix($0)
    }) {
      traits.insert(.system)
    }
    if path.contains(".simruntime/Contents/Resources/RuntimeRoot/")
      || path.contains("/CoreSimulator/Devices/")
    {
      traits.formUnion([.system, .simulator])
    }
    if path.contains(".xpc/Contents/MacOS/") { traits.insert(.xpcService) }
    if outerBundle != nil, !path.contains(".framework/"),
      terminalApps.contains(where: { path.contains($0) })
    {
      traits.insert(.terminalOrEditor)
    }
    // The Finder name of the outer bundle can change without changing its executable.
    let desktop =
      outerBundle.map { bundle in
        path == bundle + "/Contents/MacOS/Codex" || path == bundle + "/Contents/MacOS/ChatGPT"
      } ?? false
    if desktop { traits.insert(.terminalOrEditor) }
    if outerBundle != nil,
      desktop || path.contains("/Codex.app/") || path.contains("/ChatGPT.app/")
        || path.contains("/CodexCLI.app/") || path.contains("/Codex Computer Use.app/")
    {
      traits.insert(.codexDesktop)
    }
    if let outerBundle, !outerBundle.hasSuffix("/CodexCLI.app"),
      outerBundle.hasPrefix("/Applications/") || traits.contains(.codexDesktop),
      path.hasPrefix(outerBundle + "/Contents/MacOS/")
    {
      traits.insert(.application)
    }
    if args.contains(where: {
      guard $0.utf8.count >= 10 else { return false }
      return $0.range(of: "org.prismlauncher.EntryPoint", options: .literal) != nil
        || $0.range(of: "net.minecraft.client", options: .literal) != nil
        || $0.range(of: "KnotClient", options: .literal) != nil
    }) {
      traits.insert(.gameClient)
    }
    return traits
  }
  /// The agent this process is, by its executable, its first argument or the package it runs.
  package static func agent(_ p: Proc) -> String? {
    if !p.traits.isDisjoint(with: [.application, .simulator]) { return nil }
    if let name = agents[p.base] ?? agents[p.argName] { return name }
    // A hosted agent is named by its module or package, never by a loose script of that name.
    return p.program.runtime != nil && p.program.named ? agents[p.program.target] : nil
  }
  /// Desktop services supervise many sessions. They can also run from a standalone CLI install.
  static func codexService(_ p: Proc) -> String? {
    // Program.words is shortened for display. Global options can precede the subcommand.
    for word in p.args.dropFirst() + p.program.words {
      if word == "app-server" { return "Codex app server" }
      if word == "exec-server" { return "Codex execution server" }
    }
    return p.traits.contains(.codexDesktop) || p.args.isEmpty ? "Codex desktop" : nil
  }
  /// Only a known spare or a package launching its own native binary belongs
  /// to the same session. A second agent may own a different conversation.
  private static func agentWrapper(_ child: Proc, in all: [Int32: Proc]) -> Bool {
    guard let parent = all[child.parent], let tool = agent(child), agent(parent) == tool,
      parent.uid == child.uid,
      child.parentUnique == 0 || child.parentUnique == parent.identity.unique,
      tool != "Codex" || codexService(child) == nil
    else { return false }
    if tool == "Claude Code", child.args.dropFirst().first == "bg-spare" { return true }
    guard parent.program.runtime != nil, let script = parent.program.script,
      script.contains("/node_modules/"), let index = parent.args.firstIndex(of: script),
      parent.program.target == child.base || agents[parent.program.target] == tool
    else { return false }
    return parent.args.dropFirst(index + 1).elementsEqual(child.args.dropFirst())
  }

  private static func supervisors(of agents: some Sequence<Int32>, in all: [Int32: Proc]) -> Set<
    Int32
  > {
    var supervisors: Set<Int32> = []
    for id in agents {
      var parent = all[id]?.parent ?? 0
      while parent > 1, supervisors.insert(parent).inserted {
        parent = all[parent]?.parent ?? 0
      }
    }
    return supervisors
  }
  private static func sessionHosts(in all: [Int32: Proc]) -> Set<Int32> {
    supervisors(of: all.values.lazy.filter { !$0.zombie && session($0) != nil }.map(\.pid), in: all)
  }
  private static let controllerHost =
    "This job includes a declared controller. Stop the service through its controller."
  private static let controllerChanged =
    "The controller or its script changed. Verify the declaration before stopping this job."

  private static func validateController(_ w: Workload, live: [Int32: Proc]) throws {
    let declared = Controllers.declarations(in: live, fresh: true)
    guard declared[w.root.pid] == w.controller, w.controller?.verified() == w.controller else {
      throw SafetyError(controllerChanged)
    }
    if supervisors(of: declared.keys, in: live).contains(w.root.pid) {
      throw SafetyError(controllerHost)
    }
  }

  /// The app may have launched an agent since the user opened the detail view.
  package static func validateAppQuit(_ w: Workload, live: [Int32: Proc]) throws {
    guard w.section == .apps, w.blocked == nil, let root = live[w.root.pid],
      root.identity == w.id, root.uid == getuid(), root.path == w.root.path,
      root.outerBundle != nil, root.base != "bollard", agent(root) == nil,
      root.traits.isDisjoint(with: [.terminalOrEditor, .codexDesktop, .simulator]),
      !sessionHosts(in: live).contains(root.pid),
      !supervisors(
        of: live.values.lazy.filter { agent($0) != nil || isXcodeTool($0) }.map(\.pid), in: live
      ).contains(
        root.pid)
    else {
      throw SafetyError("The app changed or is hosting a session or build. It stays running.")
    }
    try validateController(w, live: live)
  }
  /// Why a terminal-bound process is part of a session rather than a workload, or nil.
  static func session(_ p: Proc) -> String? {
    let program = p.program
    if accountServices.contains(p.base) || (p.base == "op" && p.args.contains("daemon")) {
      return "an account service"
    }
    if p.named(sessions) || sessions.contains(program.target) {
      return "a login or session process"
    }
    if shells.contains(p.base), program.repl { return "an interactive shell" }
    if p.base == "ssh", !Kinds.tunnel(p) { return "a remote session" }
    if p.foreground, program.repl || interactive.contains(program.target) {
      return "an interactive terminal program"
    }
    return nil
  }
  static func role(_ p: Proc, apps: Set<Int32> = []) -> Role {
    if p.pid <= 1 || p.base == "launchd" { return .system }
    // An application the user has open is an application wherever it is installed, Apple's
    // included.
    if apps.contains(p.pid) { return .app(p.outerBundle ?? p.comm) }
    // Bollard and whatever it was started from are the observer, never the observed.
    if p.pid == getpid() || ownAncestors.contains(p.pid) {
      return agent(p).map(Role.agent) ?? .session
    }
    if !p.traits.isDisjoint(with: [.system, .xpcService]) { return .system }
    if let name = agent(p) { return .agent(name) }
    // Sharing a framework's Python.app executable does not make two scripts an app.
    if let bundle = p.appBundle { return .app(bundle) }
    return session(p) != nil ? .session : .user
  }

  /// Why a process is never signalled from Bollard, or nil when it may be.
  public static func protection(_ p: Proc) -> String? {
    if p.pid <= 1 || p.base == "launchd" { return "launchd" }
    if p.pid == getpid() { return "Bollard itself" }
    if ownAncestors.contains(p.pid) { return "the process Bollard is running under" }
    if p.uid != getuid() { return "a process owned by another user" }
    if p.traits.contains(.simulator) || p.base == "launchd_sim" { return "a Simulator process" }
    if p.traits.contains(.system) { return "a macOS system process" }
    if p.traits.contains(.xpcService) { return "an XPC service" }
    if isXcodeTool(p) { return "an Xcode build tool" }
    if let name = agent(p) {
      if name == "Codex", codexService(p) != nil { return "a shared Codex service" }
      return nil
    }
    if p.traits.contains(.terminalOrEditor) { return "a terminal or editor" }
    if p.traits.contains([.codexDesktop, .application]) { return "a Codex desktop component" }
    if p.traits.contains(.gameClient) { return "a game client" }
    return session(p)
  }
  public static func protected(_ p: Proc) -> Bool { protection(p) != nil }

  /// Codex can exec a dev server directly. Keep that branch separate both during discovery
  /// and when revalidating an agent stop, even before its first socket opens.
  static func independentJob(_ p: Proc) -> Bool {
    if shells.contains(p.base) || isXcodeTool(p) { return true }
    if p.appBundle != nil { return false }
    let names = p.program.names
    if p.program.mcpName != nil || p.args.contains("--mcp") { return false }
    if ["npm", "pnpm", "yarn", "bun", "npx"].contains(p.base) || p.program.wrapper {
      if names.contains(where: { ["dev", "preview", "serve", "start"].contains($0) }) {
        return true
      }
    }
    if let kind = Kinds.known(p.program, p) {
      return kind.name != "MCP server" && kind.name != "Browser driver"
    }
    // A project script run directly by the agent is a job even if it has an unfamiliar name.
    if let script = p.program.script, !p.program.named, !script.contains(".app/"),
      !script.contains("node_modules/"), !script.contains("site-packages/"),
      !script.hasPrefix("/") || (p.cwd != "/" && !p.cwd.isEmpty && script.hasPrefix(p.cwd + "/"))
    {
      return true
    }
    return p.program.runtime != nil
      && ["serve", "server", "preview", "http-server"].contains(p.program.target)
  }

  /// `bollard --mcp` starts servers for one agent session. Each is a job of its own, so stopping
  /// one never reaches this process, and ending the agent leaves its servers to this process.
  static func startsServers(_ p: Proc) -> Bool { p.base == "bollard" && p.args.contains("--mcp") }

  /// The processes a Stop signals, and the protected ones inside the tree it leaves alone.
  ///
  /// For an agent that is the agent and the helpers it started directly, such as MCP servers. What
  /// the agent ran through a shell is a workload of its own and keeps running.
  public static func killSet(_ root: Int32, _ all: [Int32: Proc]) -> (
    members: [Proc], excluded: [Proc]
  ) {
    processTree(root, all, children: Dictionary(grouping: all.values, by: \.parent))
  }
  private static func processTree(
    _ root: Int32, _ all: [Int32: Proc], children: [Int32: [Proc]],
    excluding: Set<Int32> = [], inspectOnly: Set<Int32> = []
  ) -> (
    members: [Proc], excluded: [Proc]
  ) {
    var members: [Proc] = []
    var excluded: [Proc] = []
    var seen: Set<Int32> = []
    var pending = [root]
    while let id = pending.popLast() {
      guard seen.insert(id).inserted, let p = all[id] else { continue }
      let isAgent = agent(p) != nil
      if id != root {
        let bundledTool =
          !inspectOnly.isEmpty && !isAgent && p.traits.contains(.codexDesktop)
          && all[root].flatMap(agent) == "Codex"
          && !p.traits.contains(.application) && p.uid == getuid()
        if excluding.contains(id) || (!inspectOnly.contains(id) && !bundledTool && protected(p)) {
          excluded.append(p)
          continue
        }
        // An agent inside someone else's tree is its own row. Inside an agent's tree, only its
        // own subprocesses and direct helpers belong to it.
        if let parent = all[p.parent], startsServers(parent) { continue }
        let parentIsAgent = all[p.parent].map { agent($0) != nil } ?? false
        if isAgent, !agentWrapper(p, in: all) { continue }
        if parentIsAgent, !isAgent, independentJob(p) { continue }
      }
      members.append(p)
      pending.append(contentsOf: (children[id] ?? []).map(\.pid))
    }
    return (members.sorted { $0.pid < $1.pid }, excluded.sorted { $0.pid < $1.pid })
  }

  /// A protected editor can account for its own protected helpers. Stop never uses this tree.
  private static func inspectedApp(
    _ root: Proc, bundle: String, children: [Int32: [Proc]], apps: Set<Int32>,
    sockets: [Int32: [Listener]]
  ) -> (members: [Proc], excluded: [Proc]) {
    var members: [Proc] = []
    var excluded: [Proc] = []
    var pending = [root]
    var seen: Set<Int32> = [root.pid]
    while let parent = pending.popLast() {
      members.append(parent)
      for child in children[parent.pid] ?? [] where seen.insert(child.pid).inserted {
        // The desktop artifact renderer runs outside the host bundle.
        let renderer =
          parent.pid == root.pid && root.traits.contains(.codexDesktop)
          && child.path.hasPrefix(NSHomeDirectory() + "/Library/Application Support/Codex/")
          && !(sockets[child.pid] ?? []).contains { $0.transport != .unix }
        guard child.uid == root.uid, !child.zombie, !apps.contains(child.pid), agent(child) == nil,
          child.appBundle == bundle || renderer
        else {
          excluded.append(child)
          continue
        }
        pending.append(child)
      }
    }
    return (members.sorted { $0.pid < $1.pid }, excluded.sorted { $0.pid < $1.pid })
  }

  /// One listener per socket. A socket inherited across fork is held by a whole family; it belongs
  /// to the holder whose parent does not hold it, which is the process that opened it.
  public static func owners(_ held: [Listener], in all: [Int32: Proc]) -> [Listener] {
    Dictionary(grouping: held, by: \.socket).values.compactMap { holders in
      let pids = Set(holders.map(\.pid))
      let top = holders.filter { !pids.contains(all[$0.pid]?.parent ?? -1) }
      return (top.isEmpty ? holders : top).min { $0.pid < $1.pid }
    }.sorted { ($0.port, $0.address, $0.path, $0.pid) < ($1.port, $1.address, $1.path, $1.pid) }
  }

  public static func workloads(
    _ all: [Int32: Proc], listeners: [Listener], labels: [Int32: String] = [:],
    orphans: Set<Identity> = [], apps: Set<Int32> = [],
    now: Double = Date().timeIntervalSince1970,
    checkout: (String) -> Checkout? = Git.checkout
  ) -> [Workload] {
    let me = getuid()
    var sockets: [Int32: [Listener]] = [:]
    for l in listeners { sockets[l.pid, default: []].append(l) }
    let children = Dictionary(grouping: all.values, by: \.parent)
    var roles: [Int32: Role] = [:]
    roles.reserveCapacity(all.count)
    for p in all.values where p.uid == me && !p.zombie {
      roles[p.pid] = role(p, apps: apps)
    }
    func isAgent(_ pid: Int32) -> Bool {
      if case .agent = roles[pid] { return true }
      return false
    }
    let simulators = simulatorGroups(in: all, children: children, sockets: sockets)
    let simulated = Set(simulators.flatMap { $0.members.map(\.pid) })
    for pid in simulated { roles[pid] = .system }
    let supervising = supervisors(
      of: roles.keys.filter { id in
        isAgent(id) && all[id].map { !agentWrapper($0, in: all) } == true
      }, in: all)
    let sessions = supervisors(
      of: roles.compactMap { id, role in
        role == .session && all[id].flatMap(session) != nil ? id : nil
      }, in: all)
    let compilerPIDs = Set(all.values.lazy.filter { $0.uid == me && isXcodeTool($0) }.map(\.pid))
    let buildHosts = supervisors(of: compilerPIDs, in: all)
    let declared = Controllers.declarations(in: all)
    func sorted(_ listeners: [Listener]) -> [Listener] {
      Array(Set(listeners)).sorted {
        ($0.transport.rawValue, $0.port, $0.address, $0.path) < (
          $1.transport.rawValue, $1.port, $1.address, $1.path
        )
      }
    }
    var result = Dictionary(uniqueKeysWithValues: simulators.map { ($0.id, $0) })
    var userRoots = Set<Int32>()
    var appRoots: [Int32: [Listener]] = [:]

    for p in all.values.sorted(by: { $0.pid < $1.pid }) {
      guard let role = roles[p.pid], !simulated.contains(p.pid) else { continue }
      let bound = sockets[p.pid] ?? []
      switch role {
      case .user:
        var root = p
        var seen: Set<Int32> = [p.pid]
        while let parent = all[root.parent], roles[parent.pid] == .user,
          !startsServers(parent), seen.insert(parent.pid).inserted
        {
          root = parent
        }
        userRoots.insert(root.pid)

      case .agent(let name):
        guard !agentWrapper(p, in: all) else { continue }
        let service = name == "Codex" ? codexService(p) : nil
        // A read-only host also accounts for protected tools such as Xcode's MCP bridge.
        // Control paths never opt in to these inspection-only members.
        var inspectOnly = Set<Int32>()
        for child in children[p.pid] ?? [] {
          guard let role = roles[child.pid], role != .session, !isAgent(child.pid),
            !shells.contains(child.base),
            service != nil
              || (protected(child) && ["safaridriver", "mcpbridge"].contains(child.base))
          else { continue }
          inspectOnly.insert(child.pid)
        }
        let set = processTree(
          p.pid, all, children: children, excluding: apps, inspectOnly: inspectOnly)
        let helpers = set.members.filter { $0.parent == p.pid && !isAgent($0.pid) }
        let place = project(p, program: nil, label: nil, checkout: checkout)
        var row = Workload(
          root: p, members: set.members, excluded: set.excluded,
          kind: Kind(name: name, icon: "sparkles"), name: service ?? place.name,
          detail: helpers.isEmpty
            ? name : "\(helpers.count) helper\(helpers.count == 1 ? "" : "s")",
          listeners: sorted(set.members.flatMap { sockets[$0.pid] ?? [] }),
          provenance: provenance(of: p, in: all, labels: labels),
          origin: origin(of: p, in: all, labels: labels), orphan: false, section: .agents,
          cautions: service == nil
            ? ["Ends this session and its unprotected helpers. Separate jobs keep running."] : [],
          blocked: service != nil
            ? "Shared Codex service. Sessions and helpers stay running."
            : supervising.contains(p.pid)
              ? "This session is hosting another agent."
              : buildHosts.contains(p.pid)
                ? "This session is running a build."
                : protection(p).map { "Bollard never quits \($0)." }, launchdLabel: labels[p.pid])
        row.branch = place.branch
        row.projectDirectory = place.directory
        result[p.identity] = row

      case .app(let bundle):
        guard !bound.isEmpty || apps.contains(p.pid) else { continue }
        // Promote to the application's main process so one row owns every helper's port.
        var root = p
        while !apps.contains(root.pid), let parent = all[root.parent],
          roles[parent.pid] == .app(bundle), !protected(parent) || apps.contains(parent.pid)
        {
          root = parent
        }
        appRoots[root.pid, default: []].append(contentsOf: bound)

      case .system, .session:
        guard !bound.isEmpty else { continue }
        result[p.identity] = Workload(
          root: p, members: [], excluded: [], kind: Kind(name: p.comm, icon: "lock"), name: p.comm,
          listeners: sorted(bound), provenance: provenance(of: p, in: all, labels: labels),
          origin: origin(of: p, in: all, labels: labels), orphan: false, section: .system,
          cautions: [],
          blocked: "Bollard never quits \(protection(p) ?? "a macOS system process").",
          launchdLabel: labels[p.pid])
      }
    }

    for (pid, bound) in appRoots {
      guard let root = all[pid], case .app(let bundle) = roles[pid] else { continue }
      let open = apps.contains(pid)
      // Quit goes through the application itself, so Apple's own can be asked like any other.
      // A terminal or editor never is: quitting it takes down what runs inside it.
      let inspect =
        root.traits.contains(.terminalOrEditor)
        || root.traits.contains([.codexDesktop, .application])
      let set =
        inspect
        ? inspectedApp(root, bundle: bundle, children: children, apps: apps, sockets: sockets)
        : processTree(root.pid, all, children: children, excluding: apps)
      let name = appName(bundle)
      let codex =
        root.traits.contains(.codexDesktop)
        && (root.base == "codex" || name == "Codex"
          || set.excluded.contains { agent($0) == "Codex" })
      let blocked: String?
      if root.base == "bollard" {
        blocked = "a Bollard menu app"
      } else if codex {
        blocked = "the Codex desktop app"
      } else if supervising.contains(pid) {
        blocked = "an app hosting a live agent"
      } else if sessions.contains(pid) {
        blocked = "an app hosting a live session"
      } else if buildHosts.contains(pid) {
        blocked = "an app hosting a build"
      } else if root.traits.contains(.terminalOrEditor) {
        blocked = "a terminal or editor"
      } else {
        blocked = open && root.traits.contains(.system) ? nil : protection(root)
      }
      let own = set.members.flatMap { sockets[$0.pid] ?? [] }
      result[root.identity] = Workload(
        root: root, members: set.members, excluded: set.excluded,
        kind: Kind(name: "App", icon: "app.dashed", web: true), name: name,
        detail: codex && name != "Codex" ? "Codex desktop" : "",
        listeners: sorted(own + bound),
        provenance: provenance(of: root, in: all, labels: labels),
        origin: origin(of: root, in: all, labels: labels), orphan: false,
        section: open || !bundle.hasPrefix("/System/") ? .apps : .system, cautions: [],
        blocked: blocked.map { "Bollard never quits \($0)." }, launchdLabel: labels[root.pid])
    }

    let home = NSHomeDirectory()
    for pid in userRoots.sorted() {
      guard let root = all[pid] else { continue }
      // Only classify a direct agent helper once, regardless of how many children it started.
      if isAgent(root.parent), !independentJob(root) { continue }
      // Include protected Apple toolchain workers in the build's footprint. They stay out of killSet.
      let set = processTree(
        pid, all, children: children, excluding: apps, inspectOnly: compilerPIDs)
      let building = !compilerPIDs.isEmpty && set.members.contains { compilerPIDs.contains($0.pid) }
      let held = sorted(set.members.flatMap { sockets[$0.pid] ?? [] })
      let reachable = held.contains { $0.transport != .unix }
      let label = labels[pid]
      let apple = label.map { $0.hasPrefix("com.apple.") || $0.hasPrefix("com.openssh.") } ?? false
      if !reachable {
        // Quiet trees that are not the user's own work: one-shot commands, Apple's launch agents
        // and the background helpers applications install under a Library folder.
        if now - Double(root.identity.start) / 1e6 < settleTime { continue }
        // Started directly by an application: its helper, such as an editor's language server.
        if case .app = roles[root.parent], !shells.contains(root.base), !building,
          all[root.parent].map(startsServers) != true
        {
          continue
        }
        if apple || root.path.hasPrefix("/Library/") || root.path.hasPrefix(home + "/Library/") {
          continue
        }
        // A daemon a toolchain leaves behind, such as Xcode's ibtoold. Its interpreters are
        // different: /usr/bin/python3 is Xcode's Python, and what it runs is the user's.
        if root.parent == 1, label == nil, root.path.contains(".app/Contents/Developer/"),
          root.program.runtime == nil, !building
        {
          continue
        }
      }
      // Look through wrappers to the process that does the work.
      var lead = root
      while lead.program.wrapper {
        let next = (children[lead.pid] ?? []).filter { roles[$0.pid] == .user }
        // A shell asleep between polls is described by its loop, not by the sleep.
        guard next.count == 1, next[0].base != "sleep" else { break }
        lead = next[0]
      }
      let program = lead.program
      var kind = Kinds.known(program, lead)
      if kind == nil {
        // A listener can identify a server behind a script. A transient build or test should
        // never rename a long-running job that happened to start it.
        let recognised = set.members.compactMap { member -> (Proc, Kind)? in
          guard
            program.wrapper
              || sockets[member.pid]?.contains(where: { $0.transport != .unix }) == true,
            let known = Kinds.known(member.program, member),
            !["Keep awake", "Log tail"].contains(known.name)
          else { return nil }
          return (member, known)
        }
        kind = (recognised.first { !(sockets[$0.0.pid] ?? []).isEmpty } ?? recognised.first)?.1
      }
      var type = kind ?? Kinds.fallback(program, lead)
      if kind == nil || kind?.name == "Watcher", held.contains(where: { $0.transport == .tcp }) {
        type.web = true
        type.inferredWeb = true
      }
      let place = project(lead, program: program, label: label, checkout: checkout)
      let orphan = orphans.contains(root.identity) && root.parent == 1 && label == nil
      var cautions: [String] = []
      if let label {
        if let service = brewService(label) {
          cautions.append(
            "Homebrew service \(service). Stopping it with brew keeps it from restarting.")
        } else {
          cautions.append(
            "Managed by launchd as \(label). launchd may restart it; Unload stops it for good.")
        }
      }
      if !set.excluded.isEmpty {
        cautions.append(
          "Leaves running: " + set.excluded.map { "\($0.base) (\($0.pid))" }.joined(separator: ", ")
        )
      }
      if set.members.contains(where: { $0.suspended }) {
        cautions.append("A suspended process will be resumed before it is stopped.")
      }
      let controller = declared[pid]?.verified()
      if type.name == "Minecraft", controller == nil {
        cautions.append("Stop lets the server save on shutdown. Force Quit skips saving.")
      }
      var row = Workload(
        root: root, members: set.members, excluded: set.excluded, kind: type, name: place.name,
        detail: program.summary, lead: lead, listeners: held,
        provenance: provenance(of: root, in: all, labels: labels),
        origin: origin(of: root, in: all, labels: labels), orphan: orphan,
        section: apple
          ? .system : reachable ? .servers : isAgent(root.parent) ? .commands : .background,
        cautions: cautions,
        blocked: apple
          ? "System services stay running."
          : building
            ? "This job includes Xcode tools. Stop it from the app or terminal running the build."
            : supervising.contains(root.pid) ? "This job is hosting an agent." : nil,
        launchdLabel: label)
      row.branch = place.branch
      row.projectDirectory = place.directory
      row.controller = controller
      if let controller { row.provenance = controller.label }
      if orphan { row.provenance = "Orphaned · observed parent exit" }
      result[root.identity] = row
    }

    // Stopping a wrapper or quitting its app would bypass the controller's shutdown routine.
    for pid in supervisors(of: declared.keys, in: all) {
      guard let id = all[pid]?.identity, result[id]?.blocked == nil else { continue }
      result[id]?.blocked = controllerHost
    }
    for pid in declared.keys {
      guard let id = all[pid]?.identity, result[id]?.blocked == nil, result[id]?.controller == nil
      else { continue }
      result[id]?.blocked = controllerChanged
    }

    // Remove nested rows; the containing workload owns metrics and actions.
    var nested = Set<Identity>()
    for row in result.values {
      for p in row.members where p.identity != row.id { nested.insert(p.identity) }
    }
    // A login service can launch the registered app, or a browser can launch a native helper
    // from another bundle. Count their IPC and memory without changing the app's control tree.
    let openBundles = Dictionary(grouping: apps.compactMap { all[$0] }, by: \.outerBundle)
    for service in result.values
    where service.section == .apps && !apps.contains(service.root.pid)
      && !nested.contains(service.id) && service.listeners.allSatisfy({ $0.transport == .unix })
    {
      let root = service.root
      var owner = root.outerBundle.flatMap { openBundles[$0] }
      if root.traits.contains(.codexDesktop), let host = all[root.parent],
        host.traits.contains(.codexDesktop), apps.contains(host.pid)
      {
        owner = [host]
      }
      guard let owner, owner.count == 1, var app = result[owner[0].identity], app.section == .apps
      else {
        if service.blocked == nil {
          result[service.id]?.blocked = "Manage this background service from its application."
        }
        continue
      }
      app.members = (app.members + service.members).sorted { $0.pid < $1.pid }
      app.listeners = sorted(app.listeners + service.listeners)
      result[app.id] = app
      nested.insert(service.id)
    }
    let order: [Lane: Int] = [
      .servers: 0, .background: 1, .agents: 2, .commands: 3, .apps: 4, .system: 5,
    ]
    return result.values.filter { !nested.contains($0.id) }.sorted {
      (order[$0.section]!, $0.name.lowercased(), $0.root.pid) < (
        order[$1.section]!, $1.name.lowercased(), $1.root.pid
      )
    }
  }

  static func brewService(_ label: String) -> String? {
    for prefix in ["homebrew.mxcl.", "sh.brew."] where label.hasPrefix(prefix) {
      let service = label.dropFirst(prefix.count)
      guard !service.isEmpty, !service.hasPrefix("-"), !service.contains("/") else { return nil }
      return String(service)
    }
    return nil
  }
  /// The project a process belongs to: its repository, else its directory, else the script's
  /// folder for jobs launchd starts in `/`, else the launchd label or the program itself.
  static func project(
    _ p: Proc, program: Program?, label: String?, checkout: (String) -> Checkout?
  ) -> (name: String, branch: String?, directory: String?) {
    func placeless(_ directory: String) -> Bool {
      directory.isEmpty || directory == "/" || directory == NSHomeDirectory()
    }
    var directory = p.cwd
    if placeless(directory), let script = program?.script, script.hasPrefix("/") {
      directory = URL(fileURLWithPath: script).deletingLastPathComponent().path
    }
    // Homebrew's Cellar is inside Homebrew's own git checkout, shared by unrelated services.
    if let label, let service = brewService(label) {
      return (service, nil, placeless(directory) ? nil : directory)
    }
    if let found = checkout(directory) {
      if found.name == ".sites-checkout", let path = found.directory {
        let project = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
        return (project, found.branch, path)
      }
      return (found.name, found.branch, found.directory ?? directory)
    }
    if !placeless(directory) {
      return (URL(fileURLWithPath: directory).lastPathComponent, nil, directory)
    }
    return (label ?? program?.target ?? p.comm, nil, nil)
  }
  static func appName(_ bundle: String) -> String {
    guard bundle.hasSuffix(".app") else { return bundle }
    return String(URL(fileURLWithPath: bundle).lastPathComponent.dropLast(4))
  }
  static let launchers = [
    ("Visual Studio Code.app", "VS Code"), ("Zed.app", "Zed"), ("Cursor.app", "Cursor"),
    ("Xcode.app", "Xcode"), ("Terminal.app", "Terminal"), ("iTerm.app", "iTerm"),
    ("Ghostty.app", "Ghostty"), ("Warp.app", "Warp"),
  ]
  /// The launcher a process is, if it is one: an agent, an editor or a terminal.
  static func launcher(_ p: Proc) -> String? {
    if let name = agent(p) { return name }
    if p.traits.contains(.codexDesktop) { return "Codex" }
    if p.path.contains("/Claude.app/") { return "Claude Code" }
    return launchers.first { p.path.contains($0.0) }?.1
  }
  /// Who launched it, for the origin filter: an agent, an editor, a terminal, launchd or Detached.
  static func origin(of root: Proc, in all: [Int32: Proc], labels: [Int32: String]) -> String {
    if labels[root.pid] != nil { return "launchd" }
    if root.t3Thread != nil || root.t3Terminal { return "T3 Code" }
    var ancestor = root.parent
    var visited = Set<Int32>()
    var shell = false
    while let a = all[ancestor], visited.insert(ancestor).inserted {
      if let name = launcher(a) { return name }
      if shells.contains(a.base) || a.named(sessions) { shell = true }
      ancestor = a.parent
    }
    // The parents are gone, but macOS still knows whose work this is.
    if root.responsible != root.pid, let owner = all[root.responsible], let name = launcher(owner) {
      return name
    }
    return shell ? "Terminal" : (root.parent == 1 ? "Detached" : "Other")
  }
  /// The same lineage in words, for the detail view.
  static func provenance(of root: Proc, in all: [Int32: Proc], labels: [Int32: String]) -> String {
    if let label = labels[root.pid] { return "launchd · \(label)" }
    let origin = origin(of: root, in: all, labels: labels)
    switch origin {
    case "Detached": return "Detached · launch origin unknown"
    case "Other": return "Parent PID \(root.parent)"
    case "Terminal":
      var ancestor = root.parent
      var visited = Set<Int32>()
      while let a = all[ancestor], visited.insert(ancestor).inserted {
        if shells.contains(a.base) { return "Terminal · \(a.base)" }
        ancestor = a.parent
      }
      return origin
    default: return origin
    }
  }

  /// Confirms the workload still describes live processes and returns the current kill set,
  /// including descendants spawned since the scan.
  @discardableResult
  public static func validate(_ w: Workload, live: [Int32: Proc]) throws -> [Proc] {
    if let blocked = w.blocked { throw SafetyError(blocked) }
    guard w.section != .system else { throw SafetyError("System services stay running.") }
    guard let root = live[w.root.pid], root.identity == w.root.identity else {
      throw SafetyError("\(w.name) already exited or its PID was reused.")
    }
    if let reason = protection(root) { throw SafetyError("Bollard never quits \(reason).") }
    try validateController(w, live: live)
    if w.section == .apps, sessionHosts(in: live).contains(root.pid) {
      throw SafetyError("\(w.name) is hosting a live session. It stays running.")
    }
    if w.section != .agents, let parent = live[root.parent], agent(parent) != nil,
      !independentJob(root)
    {
      throw SafetyError("\(w.name) belongs to a running agent. Its helpers stay attached.")
    }
    if supervisors(
      of: live.values.lazy.filter {
        !$0.zombie && (isXcodeTool($0) || (agent($0) != nil && !agentWrapper($0, in: live)))
      }.map(\.pid), in: live
    ).contains(root.pid) {
      throw SafetyError("\(w.name) is hosting an agent or a build. It stays running.")
    }
    // An app open at discovery remains a separate tree. The control path has no AppKit snapshot.
    let excluded = Set(w.excluded.filter { live[$0.pid]?.identity == $0.identity }.map(\.pid))
    let current = processTree(
      root.pid, live, children: Dictionary(grouping: live.values, by: \.parent), excluding: excluded
    ).members
    for member in current where !member.zombie {
      guard !member.path.isEmpty, !member.args.isEmpty, member.identity.start > 0,
        member.identity.version != 0, member.identity.unique != 0,
        member.pid == root.pid || member.parentUnique == 0
          || member.parentUnique == live[member.parent]?.identity.unique
      else {
        throw SafetyError(
          "Could not verify process \(member.pid) and its owner. Refresh and try again.")
      }
    }
    // Members that exited are fine; a reused PID carries a new identity and is never signalled.
    // Arguments are not compared: exec advances the identity, so a change without one is only a
    // new title, which npm gives itself moments after it starts.
    for old in w.members {
      guard let now = live[old.pid], now.identity == old.identity else { continue }
      guard now.path == old.path, now.uid == old.uid else {
        throw SafetyError("Process \(old.pid) changed identity. Refresh and try again.")
      }
    }
    return current
  }
}

public struct SafetyError: LocalizedError {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}
