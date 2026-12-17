import AppKit
import BollardCore
import Foundation
import Synchronization

let version = "4.2.6"
let isPreview = Bundle.main.bundleIdentifier == "com.fortunexbt.bollard.preview"

/// The applications the user has open: the ones with a Dock icon.
func openApplications() -> Set<Int32> {
  Set(
    NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(
      \.processIdentifier))
}

/// Each app's activation policy, asked at most every five minutes. Asking is a round trip to
/// LaunchServices per app, which made it the largest cost of a scan with the panel closed.
private let policies = Mutex<[Int32: (launched: Date?, asked: Date, policy: Int)]>([:])

/// Counts changes to the running apps. AppKit updates the list on the main thread as apps launch
/// and quit, so a roster built since the last change is still right.
private let rosterChanges = Mutex(0)
private let rosterWatch = NSWorkspace.shared.observe(\.runningApplications) {
  _, _ in rosterChanges.withLock { $0 += 1 }
}
private let roster = Mutex<
  (changes: Int, built: Date, apps: (all: Set<Int32>, accessories: Set<Int32>))?
>(nil)

/// Only top-level apps in Applications. Exclude nested login items, XPC helpers and this process.
/// Each scan asks for it, and building it costs a LaunchServices round trip per app, so it is
/// built again only after an app launches or quits, or after five minutes for policy changes.
func applicationRoster() -> (all: Set<Int32>, accessories: Set<Int32>) {
  _ = rosterWatch
  let changes = rosterChanges.withLock { $0 }
  if let kept = roster.withLock({ $0 }), kept.changes == changes,
    Date().timeIntervalSince(kept.built) < 300
  {
    return kept.apps
  }
  let apps = buildRoster()
  roster.withLock { $0 = (changes, Date(), apps) }
  return apps
}

private func buildRoster() -> (all: Set<Int32>, accessories: Set<Int32>) {
  let running = NSWorkspace.shared.runningApplications
  let now = Date()
  let policy = policies.withLock { known in
    var fresh: [Int32: (launched: Date?, asked: Date, policy: Int)] = [:]
    for app in running {
      let pid = app.processIdentifier
      if let entry = known[pid], entry.launched == app.launchDate,
        now.timeIntervalSince(entry.asked) < 300
      {
        fresh[pid] = entry
      } else {
        fresh[pid] = (app.launchDate, now, app.activationPolicy.rawValue)
      }
    }
    known = fresh
    return fresh.mapValues(\.policy)
  }
  let regular = Set(
    running.filter {
      policy[$0.processIdentifier] == NSApplication.ActivationPolicy.regular.rawValue
    }
    .map(\.processIdentifier))
  let menu = Set(
    running.compactMap { app -> Int32? in
      guard policy[app.processIdentifier] == NSApplication.ActivationPolicy.accessory.rawValue,
        app.processIdentifier != getpid(),
        let path = app.bundleURL?.path, path.hasSuffix(".app"), !path.contains(".app/"),
        path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
      else { return nil }
      return app.processIdentifier
    })
  return (regular.union(menu), menu)
}

enum CLI {
  static func describe(_ w: Workload) -> [String: Any] {
    let share = CommandPrivacy.canRemember(w.root.args)
    let threads = w.threads
    return [
      "name": w.name, "runs": w.publicDetail, "kind": w.kind.name, "section": w.section.rawValue,
      "pid": w.root.pid, "ports": w.ports,
      "listeners": w.listeners.filter { $0.transport != .unix }.map {
        [
          "address": $0.address, "port": $0.port, "wildcard": $0.wildcard, "pid": $0.pid,
          "transport": $0.transport.rawValue,
        ]
      },
      "sockets": w.listeners.filter { $0.transport == .unix }.map(\.path),
      "processes": w.members.map(\.pid), "memory": w.resident, "footprint": w.memory,
      "cpu": w.cpu, "uptime": Int(w.uptime),
      "threads": threads?.total ?? NSNull(), "runnableThreads": threads?.runnable ?? NSNull(),
      "threadsMeasuredProcesses": threads?.measured ?? 0,
      "threadsComplete": threads?.complete ?? false,
      "provenance": w.provenance, "origin": w.origin, "branch": w.branch ?? NSNull(),
      "directory": w.root.cwd,
      "command": share ? w.root.command : "", "cautions": w.cautions,
      "blocked": w.blocked ?? NSNull(),
      "launchd": w.launchdLabel ?? NSNull(), "exposed": w.exposed, "orphan": w.orphan,
      "url": w.url?.absoluteString ?? NSNull(),
    ]
  }
  static func matches(_ query: String, _ w: Workload) -> Bool {
    w.matches(query, alias: w.name)
  }
  static func table(_ workloads: [Workload]) -> String {
    var lines: [String] = []
    for w in workloads {
      let state = w.blocked ?? (w.cautions.isEmpty ? "stoppable" : w.cautions[0])
      lines.append(
        [
          w.section.rawValue, w.name, w.publicDetail, w.kind.name,
          w.endpoints.joined(separator: ","), memoryText(w.memory),
          "PID \(w.root.pid)", w.origin + (w.branch.map { " · \($0)" } ?? ""), state,
        ].joined(separator: "\t"))
    }
    return lines.joined(separator: "\n")
  }
  static func json(_ workloads: [Workload]) throws -> String {
    let data = try JSONSerialization.data(
      withJSONObject: workloads.map(describe), options: [.prettyPrinted, .sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }
  /// CLI and MCP actions use the same exact target and live listener checks.
  static func stop(_ argument: String, _ signal: Signal, in scan: Scan, agents: Bool = true) -> (
    report: [String], stillRunning: Bool, found: Bool
  ) {
    do {
      guard
        let target = try StopTarget.resolve(
          argument, in: scan.workloads, listeners: scan.listeners, agents: agents)
      else { return (["Nothing matches \(argument)."], false, false) }
      let w = target.workload
      if let blocked = w.blocked {
        return (["\(w.name) (PID \(w.root.pid)): \(blocked)"], true, true)
      }
      let outcome = try Controller.stop(w, signal, requiringPort: target.port)
      if outcome.done {
        let n = outcome.signalled.count
        return (
          [
            "\(signal.rawValue): \(w.name) (PID \(w.root.pid)) exited · \(n) process\(n == 1 ? "" : "es")"
          ], false, true
        )
      }
      let left = outcome.remaining.map { "\($0.pid)" }.joined(separator: " ")
      return (["\(signal.rawValue): \(w.name) still running: \(left)"], true, true)
    } catch { return ([error.localizedDescription], true, true) }
  }
  static let help = """
    Bollard \(version) — servers, background jobs and agents running on this Mac
      bollard                        run the menu bar app
      bollard --preview <url|file> [title] share a local site or screenshot in Previews
      bollard --list [query]         table of every lane, optionally filtered
      bollard --json [query]         the same as JSON, for scripts and agents
      bollard <query>                shorthand for --list <query>, e.g. `bollard :3000`
      bollard --stop <target>        stop a job and its tree with SIGTERM, wait 4 s, exit 2 if refused or still running
        Target a port with :3000 or port:3000, or a workload root with pid:1234.
        A bare number or project name must be unambiguous. Use pid:<root> for agents, apps and groups of independent servers.
      bollard --interrupt <target>   SIGINT, like Ctrl-C
      bollard --kill <target>        SIGKILL
      bollard --free-port [start]    first free port from start (default 3000), exit 3 if none
      bollard --wait-port <port> [s] wait until the port accepts connections, exit 2 on timeout
      bollard --wait-free <port> [s] wait until the port can be bound again, exit 2 on timeout
      bollard --mcp                  Model Context Protocol server on stdio, for coding agents
      bollard --login-status         launch-at-login state
    """
}

extension Proc {
  var publicSummary: String {
    CommandPrivacy.canRemember(args)
      && !CommandPrivacy.containsSensitiveArguments([program.summary])
      ? program.summary : comm
  }

  var canCopyCommand: Bool {
    !args.isEmpty && args.count <= 256 && args.allSatisfy { $0.utf8.count <= 4096 }
      && !CommandPrivacy.containsSensitiveArguments(args)
  }
}

extension Workload {
  /// Agent summaries and CLI output omit embedded shell source and sensitive flags.
  var publicDetail: String {
    if section == .agents || section == .apps { return detail }
    return CommandPrivacy.canRemember(lead.args)
      && !CommandPrivacy.containsSensitiveArguments([detail])
      ? detail : lead.comm
  }
}
