import Foundation
import ProcessBridge

public enum Signal: String, Sendable, CaseIterable {
  case terminate = "Stop"
  case interrupt = "Interrupt"
  case kill = "Force Quit"
  var number: Int32 {
    switch self {
    case .terminate: return SIGTERM
    case .interrupt: return SIGINT
    case .kill: return SIGKILL
    }
  }
  /// How long to wait for the tree to exit before reporting what remains.
  public var grace: TimeInterval { self == .kill ? 1.5 : 4 }
}

public struct Outcome: Sendable {
  public var signalled: [Proc]
  public var remaining: [Proc]
  public var done: Bool { remaining.isEmpty }
}

/// Resolve an action independently of the search filter. A port belongs to a listener and a PID
/// must identify a workload root. Neither a helper's PID nor its port can select an agent session.
package struct StopTarget {
  package let workload: Workload
  package let port: Int?

  package static func resolve(
    _ argument: String, in rows: [Workload], listeners: [Listener], agents: Bool
  ) throws -> StopTarget? {
    let explicitPID = argument.hasPrefix("pid:")
    let explicitPort = argument.hasPrefix("port:") || argument.hasPrefix(":")
    let matches: [Workload]
    var port: Int?
    if explicitPID || explicitPort || argument.allSatisfy(\.isNumber) {
      let digits =
        argument.firstIndex(of: ":").map {
          argument[argument.index(after: $0)...]
        } ?? argument[...]
      guard digits.allSatisfy(\.isNumber), let number = Int32(digits), number > 0,
        !explicitPort || number <= 65535
      else { throw SafetyError("Specify a port from 1 to 65535 or a positive root PID.") }
      let byPID = rows.filter { w in
        w.root.pid == number || w.members.contains { $0.pid == number }
      }
      let byPort = rows.filter { $0.ports.contains(Int(number)) }
      let held = listeners.filter { $0.port == Int(number) && $0.transport != .unix }
      let hasPort = !byPort.isEmpty || !held.isEmpty
      if !explicitPID, !explicitPort, hasPort, !byPID.isEmpty {
        throw SafetyError("\(number) matches a port and a PID. Use :\(number) or pid:\(number).")
      }
      if explicitPort || (!explicitPID && hasPort) {
        matches = byPort
        port = Int(number)
        let owners = Set(byPort.flatMap(\.listeners).filter { $0.port == Int(number) }.map(\.pid))
        guard held.allSatisfy({ owners.contains($0.pid) }) else {
          throw SafetyError("Cannot verify every owner of port \(number). Choose a root PID.")
        }
      } else {
        matches = byPID
        if let parent = matches.first(where: { $0.root.pid != number }) {
          throw SafetyError(
            "PID \(number) is part of \(parent.name). Choose a workload root instead.")
        }
      }
    } else {
      matches = rows.filter {
        $0.section != .agents && $0.name.localizedCaseInsensitiveCompare(argument) == .orderedSame
      }
    }
    guard let w = matches.first else { return nil }
    guard matches.count == 1 else {
      throw SafetyError(
        "Multiple workloads match \(argument). Choose a root PID with pid:<number>.")
    }
    if w.section == .agents || Policy.agent(w.root) != nil {
      guard agents else { throw SafetyError("Bollard's MCP server never ends agent sessions.") }
      guard explicitPID else {
        throw SafetyError("Ending an agent requires its explicit root pid:<number>.")
      }
    }
    if w.section == .apps, !explicitPID || !agents {
      throw SafetyError("Quit an app from its own row or specify its root PID in the CLI.")
    }
    if let port { try verifyPort(port, in: w, targets: w.members, listeners: listeners) }
    return StopTarget(workload: w, port: port)
  }

  /// A port may select a launcher and its server, but never a sibling server in another branch.
  /// Both snapshots use the same deduplicated owners for sockets inherited across a fork.
  package static func verifyPort(
    _ port: Int, in w: Workload, targets: [Proc], listeners: [Listener]
  ) throws {
    let members = Dictionary(targets.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
    let expected = Set(w.listeners.filter { $0.port == port && $0.transport != .unix })
    let current = Set(listeners.filter { $0.port == port && $0.transport != .unix })
    guard w.section != .agents, w.section != .apps, !expected.isEmpty, current == expected,
      members[w.root.pid]?.identity == w.id,
      expected.allSatisfy({ socket in
        guard socket.socket != 0, let holder = members[socket.pid] else { return false }
        return w.members.contains { $0.identity == holder.identity }
      })
    else { throw SafetyError("The owner of port \(port) changed. Refresh and try again.") }

    // Trace only paths to network listeners. A second child of any parent means the paths fork.
    var visited: Set<Int32> = [w.root.pid]
    var parents = Set<Int32>()
    for socket in listeners where socket.transport != .unix && members[socket.pid] != nil {
      var pid = socket.pid
      while visited.insert(pid).inserted {
        guard let parent = members[pid]?.parent, parents.insert(parent).inserted else {
          throw SafetyError(
            "Port \(port) shares a workload with other servers. Use pid:\(w.root.pid) to stop the whole job."
          )
        }
        pid = parent
      }
    }
  }
}

public enum Controller {
  private enum Scope { case job, reviewed, restart }
  private struct Pending {
    let signalled: [Proc]
    let targets: [Proc]
    let deadline: Date
  }

  /// Signals the workload, then waits for the entire validated tree to exit.
  public static func stop(_ w: Workload, _ signal: Signal = .terminate, requiringPort: Int? = nil)
    throws -> Outcome
  {
    let request = try begin(w, signal, scope: .job, requiringPort: requiringPort)
    let remaining = try wait(for: request.targets, upTo: request.deadline.timeIntervalSinceNow)
    return Outcome(signalled: request.signalled, remaining: remaining)
  }
  /// Replay is valid only for the exact command, checkout and children the user saw.
  package static func stopForRestart(_ w: Workload) throws -> Bool {
    let request = try begin(w, .terminate, scope: .restart)
    return try wait(for: request.targets, upTo: request.deadline.timeIntervalSinceNow).isEmpty
  }
  /// Signals one process inside a workload, leaving the rest of the tree alone.
  public static func stop(_ p: Proc, in w: Workload, _ signal: Signal) throws -> Outcome {
    guard w.controller == nil else {
      throw SafetyError("Stop this service through its controller.")
    }
    let live = try Native.snapshot()
    let targets = try Policy.validate(w, live: live)
    guard let target = targets.first(where: { $0.identity == p.identity }) else {
      throw SafetyError("Process \(p.pid) already exited.")
    }
    let signalled = try send(signal, to: [target])
    return Outcome(signalled: signalled, remaining: try wait(for: [target], upTo: signal.grace))
  }
  public static func stopAll(
    _ workloads: [Workload], _ signal: Signal = .terminate, verifyInactivity: Bool = false
  ) -> [Identity:
    Result<Outcome, SafetyError>]
  {
    var results: [Identity: Result<Outcome, SafetyError>] = [:]
    var pending: [Identity: Pending] = [:]
    var owner: [Identity: Identity] = [:]
    for w in workloads {
      for member in w.members {
        if let other = owner[member.identity], other != w.id {
          let error = SafetyError("The reviewed jobs overlap. Refresh and review them again.")
          results[w.id] = .failure(error)
          results[other] = .failure(error)
        } else {
          owner[member.identity] = w.id
        }
      }
    }
    for w in workloads where results[w.id] == nil && pending[w.id] == nil {
      do {
        pending[w.id] = try begin(w, signal, scope: .reviewed, verifyInactivity: verifyInactivity)
      } catch {
        results[w.id] = .failure(SafetyError(error.localizedDescription))
      }
    }
    // A single table read per poll, with an independent deadline for each controller.
    while !pending.isEmpty {
      do {
        let alive = try running()
        let now = Date()
        for (id, request) in pending {
          let remaining = request.targets.filter(alive)
          guard remaining.isEmpty || now >= request.deadline else { continue }
          results[id] = .success(Outcome(signalled: request.signalled, remaining: remaining))
          pending[id] = nil
        }
      } catch {
        for id in pending.keys { results[id] = .failure(SafetyError(error.localizedDescription)) }
        break
      }
      if !pending.isEmpty { Thread.sleep(forTimeInterval: 0.05) }
    }
    return results
  }
  private static func begin(
    _ w: Workload, _ signal: Signal, scope: Scope, requiringPort: Int? = nil,
    verifyInactivity: Bool = false
  )
    throws -> Pending
  {
    let live = try Native.snapshot()
    let targets =
      scope == .job
      ? try Policy.validate(w, live: live).filter { !$0.zombie }
      : try reviewedTargets(w, live: live, forRestart: scope == .restart)
    guard let root = targets.first(where: { $0.identity == w.id }) else {
      throw SafetyError("\(w.name) already exited.")
    }
    if let port = requiringPort {
      let owners = Policy.owners(try Native.sockets(), in: live)
      try StopTarget.verifyPort(port, in: w, targets: targets, listeners: owners)
    }
    if scope != .job { try verifyReview(w, targets: targets, live: live) }
    if verifyInactivity && w.formerAgent != nil {
      let now = Date()
      guard w.autoCleanCandidate(at: now),
        w.members.allSatisfy({ p in
          var runnable: Int32 = -1
          let threads = dp_thread_count(p.pid, &runnable)
          guard threads > 0, Int(threads) <= (p.threadCount ?? 0), runnable == 0,
            let usage = Native.usage(p.pid),
            usage.memory <= p.memory || usage.memory - p.memory < Activity.activeGrowth
          else { return false }
          return p.activity.stillQuiet(cpuThen: p.cpuTime, cpuNow: usage.cpu, now: now)
        })
      else { throw SafetyError("The helper is active or its sample is too old. Review it again.") }
    }
    if let controller = w.controller, signal != .kill {
      // The script shuts down its own children. Always verify that they exit too.
      return Pending(
        signalled: try send(.terminate, to: [root]), targets: targets,
        deadline: Date().addingTimeInterval(controller.stopTimeout))
    }
    let ordered = [root] + targets.filter { $0.identity != root.identity }
    return Pending(
      signalled: try send(signal, to: ordered), targets: targets,
      deadline: Date().addingTimeInterval(signal.grace))
  }
  /// A confirmed selection authorizes exactly the tree that was reviewed. A normal single-row
  /// stop can still follow children created since discovery.
  package static func reviewedTargets(_ w: Workload, live: [Int32: Proc], forRestart: Bool = false)
    throws -> [Proc]
  {
    if forRestart, let reason = w.restartReason { throw SafetyError(reason) }
    let targets = try Policy.validate(w, live: live)
    guard
      w.section == .servers || w.section == .background || (forRestart && w.section == .commands),
      w.launchdLabel == nil,
      w.excluded.isEmpty, !targets.isEmpty
    else {
      throw SafetyError("Only unmanaged servers and background jobs can be stopped together.")
    }
    let old = Dictionary(w.members.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a })
    let pids = Set(targets.map(\.pid))
    guard old.count == w.members.count, old.count == targets.count, old[w.id] != nil,
      !live.values.contains(where: { pids.contains($0.parent) && !pids.contains($0.pid) }),
      targets.allSatisfy({ p in
        guard let shown = old[p.identity] else { return false }
        if p.parent > 1 {
          guard let parent = live[p.parent], !parent.zombie, p.parentUnique != 0,
            p.parentUnique == parent.identity.unique
          else { return false }
        }
        return !p.path.isEmpty && !p.cwd.isEmpty && !p.args.isEmpty && p.identity.start != 0
          && p.identity.unique != 0 && p.identity.version != 0 && !p.zombie && !p.suspended
          && !Policy.protected(p) && Policy.agent(p) == nil && p.parent == shown.parent
          && p.parentUnique == shown.parentUnique && p.responsible == shown.responsible
          && p.pgid == shown.pgid && p.foreground == shown.foreground && p.cwd == shown.cwd
          && (p.args == shown.args || p.retitled)
          && p.codexThread == shown.codexThread && p.hasTerminal == shown.hasTerminal
          && p.t3Thread == shown.t3Thread && p.t3Terminal == shown.t3Terminal
      })
    else { throw SafetyError("The reviewed tree for \(w.name) changed. Review it again.") }
    if let agent = w.formerAgent {
      guard agent.pid > 1, agent.start != 0, agent.unique != 0, agent.version != 0,
        live[agent.pid] == nil, w.section == .background, w.orphan, w.root.parent == 1,
        w.controller == nil, w.listeners.isEmpty,
        !targets.contains(where: { $0.foreground || $0.hasTerminal || $0.t3Terminal })
      else { throw SafetyError("\(w.name) is no longer an idle orphaned helper.") }
    }
    return targets
  }

  private static func verifyReview(_ w: Workload, targets: [Proc], live: [Int32: Proc]) throws {
    let labels = try Native.launchdLabels()
    guard !labels.isEmpty, targets.allSatisfy({ labels[$0.pid] == nil }) else {
      throw SafetyError("Cannot confirm that \(w.name) is unmanaged.")
    }
    let unchanged: Bool
    if w.listeners.isEmpty {
      unchanged = targets.allSatisfy { Native.hasNoListeners($0.pid) }
    } else {
      let held = targets.flatMap { Native.sockets(of: $0.pid) }
      unchanged = Set(Policy.owners(held, in: live)) == Set(w.listeners)
    }
    guard unchanged else { throw SafetyError("Listeners changed for \(w.name). Review it again.") }
    // A snapshot can omit an unreadable child. Check the kernel's whole tree as well.
    let pids = Set(targets.map(\.pid))
    let table = Dictionary(try Native.table().map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
    guard w.formerAgent.map({ table[$0.pid] == nil }) ?? true,
      !table.values.contains(where: { pids.contains($0.ppid) && !pids.contains($0.pid) }),
      targets.allSatisfy({ p in
        guard let e = table[p.pid] else { return false }
        return e.start == p.identity.start && e.ppid == p.parent && e.uid == p.uid
          && e.pgid == p.pgid
          && (e.foreground != 0) == p.foreground && (e.tty != 0) == p.hasTerminal
          && e.status != 4 && e.status != 5
          && Native.generation(p.pid) == p.identity.version
      })
    else { throw SafetyError("The process tree for \(w.name) changed. Refresh and try again.") }
  }
  /// Root first so supervisors learn about the shutdown before their children vanish.
  private static func send(_ signal: Signal, to targets: [Proc]) throws -> [Proc] {
    var signalled: [Proc] = []
    for p in targets {
      do {
        if p.suspended { try Native.signal(p, SIGCONT) }
        try Native.signal(p, signal.number)
        signalled.append(p)
      } catch let error as SafetyError {
        // A supervisor may have already reaped a child. A changed identity alone is not proof.
        if !signalled.isEmpty, error.message.contains("already exited") {
          let alive = try running()
          if !alive(p) { continue }
        }
        throw error
      }
    }
    return signalled
  }
  private static func running() throws -> (Proc) -> Bool {
    let table = Dictionary(try Native.table().map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
    return { p in
      guard let e = table[p.pid], e.start == p.identity.start else { return false }
      return e.status != 5
    }
  }
  /// Polls the process table until every process is gone or reaped, or the deadline passes.
  public static func wait(for procs: [Proc], upTo seconds: TimeInterval) throws -> [Proc] {
    let deadline = Date().addingTimeInterval(seconds)
    var remaining = procs
    while !remaining.isEmpty {
      remaining = remaining.filter(try running())
      if remaining.isEmpty || Date() >= deadline { break }
      Thread.sleep(forTimeInterval: 0.05)
    }
    return remaining
  }
  /// Always resolve a service again at confirmation. A user label can outlive its original PID.
  public static func stopService(_ w: Workload) throws {
    let live = try Native.snapshot()
    let labels = try Native.launchdLabels()
    let label = try reviewedService(w, live: live, labels: labels)
    guard Native.generation(w.root.pid) == w.id.version else {
      throw SafetyError("The service restarted. Review it again.")
    }
    if let service = w.brewService { try brewStop(service) } else { try unloadLaunchAgent(label) }
  }
  package static func reviewedService(_ w: Workload, live: [Int32: Proc], labels: [Int32: String])
    throws -> String
  {
    guard w.section == .servers || w.section == .background, w.blocked == nil,
      w.controller == nil, w.root.uid == getuid(), w.root.parent == 1, w.id.version != 0,
      let label = w.launchdLabel, !label.isEmpty, !label.hasPrefix("com.apple."),
      !label.contains("/"), !label.contains(where: \.isWhitespace), labels[w.root.pid] == label,
      labels.values.filter({ $0 == label }).count == 1,
      let root = live[w.root.pid], root.parent == 1, !root.zombie, root.identity == w.id,
      !Policy.protected(root), Policy.agent(root) == nil,
      try Policy.validate(w, live: live).contains(where: { $0.identity == w.id })
    else { throw SafetyError("The launch service changed. Refresh and review it again.") }
    return label
  }
  package static func unloadLaunchAgent(_ label: String) throws {
    _ = try Native.output("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"], timeout: 10)
  }
  private static func brewStop(_ service: String) throws {
    let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    }
    guard let brew else { throw SafetyError("Homebrew is not installed.") }
    _ = try Native.output(brew, ["services", "stop", service], timeout: 30)
  }
}
