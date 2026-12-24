import Darwin
import Foundation
import ProcessBridge

/// Everything one command left running. Its process group and their descendants belong to it, and
/// so does a daemon that detached from both, which still carries the tag in its environment.
///
/// The process that started the command must not reap it while the job is in use. Until then the
/// kernel keeps the PID, so the group's number can never belong to anyone else.
package struct StartedJob: Sendable {
  package static let variable = "BOLLARD_SERVER"
  package let root: Int32
  private let tag: String
  private let began: UInt64
  /// Daemons by PID, with their start time.
  private var detached: [Int32: UInt64] = [:]

  package init(root: Int32, tag: String, began: Date) {
    self.root = root
    self.tag = tag
    self.began = UInt64(began.timeIntervalSince1970 * 1e6)
  }

  package func leads(_ pid: Int32) -> Bool {
    guard pid != root else { return true }
    guard let members = try? snapshot().members else { return false }
    return members.contains { e in e.pid == pid && !members.contains { $0.pid == e.ppid } }
  }

  package struct Snapshot {
    package let exited: Bool
    package let members: [DPEntry]
    /// The process to name: the command itself, or what it left behind when it exited.
    package var root: Int32? {
      let pids = Set(members.map(\.pid))
      return members.filter { !pids.contains($0.ppid) }.max { a, b in
        // Whatever holds a port matters more than a helper that was put in the background.
        (listens(a) ? 1 : 0, b.pid) < (listens(b) ? 1 : 0, a.pid)
      }?.pid
    }
    private func listens(_ top: DPEntry) -> Bool {
      let holders = Set(listeners.map(\.pid))
      return members.contains { e in
        var pid = e.pid
        var steps = 0
        while holders.contains(e.pid), steps < 64 {
          if pid == top.pid { return true }
          guard let parent = members.first(where: { $0.pid == pid })?.ppid else { return false }
          pid = parent
          steps += 1
        }
        return false
      }
    }
    /// TCP listeners of every member.
    package var listeners: [Listener] {
      members.flatMap { Native.sockets(of: $0.pid) }.filter { $0.transport == .tcp }
    }
  }

  package func snapshot() throws -> Snapshot { snapshot(of: try Native.table()) }

  private func snapshot(of table: [DPEntry]) -> Snapshot {
    let mine = table.filter { $0.uid == getuid() && $0.pid > 1 }
    let children = Dictionary(grouping: mine, by: \.ppid)
    var pending = mine.filter { $0.pgid == root || detached[$0.pid] == $0.start }
    var seen = Set<Int32>()
    var members: [DPEntry] = []
    while let e = pending.popLast() {
      guard seen.insert(e.pid).inserted else { continue }
      if e.status != 5 { members.append(e) }
      pending += children[e.pid] ?? []
    }
    return Snapshot(
      exited: mine.first { $0.pid == root }.map { $0.status == 5 } ?? true, members: members)
  }

  /// Takes in daemons that detached since the last look, then returns the job. Only called while
  /// the command starts. An app the command opened inherits the tag too, and is the user's.
  package mutating func adopt() throws -> Snapshot {
    let table = try Native.table()
    for e in table
    where e.ppid == 1 && e.uid == getuid() && e.status != 5 && e.pgid != root
      && e.start + 1_000_000 >= began && detached[e.pid] != e.start
      && Native.serverTag(e.pid) == tag
    {
      guard let p = Native.proc(e, me: getuid()), p.outerBundle == nil || p.appBundle == nil,
        !Policy.protected(p), Policy.agent(p) == nil
      else { continue }
      detached[e.pid] = e.start
    }
    return snapshot(of: table)
  }

  /// Signals the whole job and waits for it to exit. Returns how many processes it signalled and
  /// what is left.
  package func stop(_ signal: Signal) throws -> (signalled: Int, left: [Int32]) {
    let began = Date()
    var sent = Set<Identity>()
    var known: [Int32: UInt64] = [:]
    while true {
      let table = try Native.table()
      var live = snapshot(of: table).members
      // A child in a session of its own can outlive the parent that tied it to the job.
      let found = Set(live.map(\.pid))
      live += table.filter {
        known[$0.pid] == $0.start && $0.status != 5 && !found.contains($0.pid)
      }
      let waited = Date().timeIntervalSince(began)
      if live.isEmpty || waited > signal.grace { return (sent.count, live.map(\.pid).sorted()) }
      for e in live.sorted(by: {
        ($0.pid != root ? 1 : 0, $0.pid) < ($1.pid != root ? 1 : 0, $1.pid)
      }) {
        // What appears later may be the job's own cleanup, so give it a second to finish.
        guard waited < 0.01 || sent.isEmpty || known[e.pid] == e.start || waited > 1 else {
          continue
        }
        known[e.pid] = e.start
        guard let p = Native.proc(e, me: getuid()), !sent.contains(p.identity) else { continue }
        do {
          if p.suspended { try Native.signal(p, SIGCONT) }
          try Native.signal(p, signal.number)
          sent.insert(p.identity)
        } catch { continue }  // It exited or ran exec. The next pass sees which.
      }
      Thread.sleep(forTimeInterval: 0.05)
    }
  }
}

extension Native {
  /// The `start_server` call a process descends from, by its environment.
  static func serverTag(_ pid: Int32) -> String? {
    var tags = DPThreadTags()
    _ = [CChar](unsafeUninitializedCapacity: argumentCapacity) { buffer, count in
      _ = dp_args(pid, buffer.baseAddress!, Int32(buffer.count), &tags)
      count = 0
    }
    return tags.server.0 == 0 ? nil : cString(&tags.server)
  }
}
