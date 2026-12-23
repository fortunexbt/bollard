import Foundation
import ProcessBridge
import Synchronization

/// CPU time in nanoseconds at a wall-clock time in microseconds.
package struct CPUSample: Sendable {
  let cpu: UInt64
  let at: UInt64
  package init(cpu: UInt64, at: UInt64) {
    self.cpu = cpu
    self.at = at
  }
  init(cpu: UInt64, date: Date) {
    self.init(cpu: cpu, at: UInt64(max(0, date.timeIntervalSince1970) * 1_000_000))
  }
  /// Since the previous reading, like Activity Monitor. A process seen for the first time gets
  /// its average since it started.
  package func percent(since previous: CPUSample?, start: UInt64) -> Double {
    let (cpu, wall) =
      if let previous, previous.cpu <= cpu, previous.at < at {
        (cpu - previous.cpu, at - previous.at)
      } else { (cpu, at > start ? at - start : 0) }
    guard wall > 0 else { return 0 }
    return Double(cpu) / 1_000 / Double(wall) * 100
  }
}

/// Read-only process metrics. A kernel name and start time are sufficient for display, never control.
package struct ProcessReading: Identifiable, Hashable, Sendable {
  package let id: Identity
  package let name: String
  package let cpu: Double
  package let resident: UInt64
  package let system: Bool

  /// The user's own processes come from libproc, which answers even while the kernel's process
  /// table is blocked. Only ps, which runs as root, can measure system processes, and on a loaded
  /// Mac it can take minutes, so those rows are added when it answers in time.
  package static func snapshot() throws -> [ProcessReading] {
    let user = getuid()
    let before = try Native.table()
    let first = records(before, user: user)
    let now = UInt64(Date().timeIntervalSince1970 * 1_000_000)
    var usage: [Int32: (resident: UInt64, cpu: UInt64)] = [:]
    for (pid, record) in first where record.uid == user {
      if let u = Native.usage(pid) { usage[pid] = (u.resident, u.cpu) }
    }
    let text = try? Native.output("/bin/ps", ["-A", "-o", "pid=,uid=,%cpu=,rss=,ucomm="])
    let after = try Native.table()
    let last = records(after, user: user)
    var rows: [ProcessReading] = []
    rows.reserveCapacity(last.count)
    var seen: [Identity: CPUSample] = [:]
    let earlier = samples.withLock { $0 }
    for (pid, u) in usage {
      guard let record = first[pid], last[pid] == record else { continue }
      let id = Identity(pid: pid, start: record.start, unique: 0, version: 0)
      let sample = CPUSample(cpu: u.cpu, at: now)
      seen[id] = sample
      rows.append(
        ProcessReading(
          id: id, name: record.name, cpu: sample.percent(since: earlier[id], start: record.start),
          resident: u.resident, system: false))
    }
    samples.withLock { $0 = seen }
    if let text {
      rows += reconcile(text, before: before, after: after, user: user).filter(\.system)
    }
    guard !rows.isEmpty else { throw SafetyError("Process measurements are unavailable.") }
    return rows
  }

  private static let samples = Mutex<[Identity: CPUSample]>([:])

  private struct Record: Equatable {
    let uid: UInt32
    let start: UInt64
    let name: String
  }

  private static func records(_ entries: [DPEntry], user: UInt32) -> [Int32: Record] {
    var result: [Int32: Record] = [:]
    result.reserveCapacity(entries.count)
    for var entry in entries
    where entry.pid > 0 && entry.start > 0 && entry.status != 5
      && (entry.uid == user || entry.uid < 500)
    {
      let name = Native.cString(&entry.comm).trimmingCharacters(in: .whitespaces)
      guard !name.isEmpty, !name.contains("/"), !name.contains("\\"),
        name.rangeOfCharacter(from: .controlCharacters) == nil
      else { continue }
      result[entry.pid] = Record(uid: entry.uid, start: entry.start, name: name)
    }
    return result
  }

  /// ps reports RSS in KiB and has no process generation. Only retain an unchanged kernel
  /// identity across the command, with the same UID and kernel name in all three observations.
  package static func reconcile(
    _ text: String, before: [DPEntry], after: [DPEntry], user: UInt32
  ) -> [ProcessReading] {
    let first = records(before, user: user)
    var last = records(after, user: user)
    var result: [ProcessReading] = []
    result.reserveCapacity(last.count)
    for line in text.split(whereSeparator: \.isNewline) {
      let fields = line.split(maxSplits: 4, whereSeparator: \.isWhitespace)
      guard fields.count == 5, let pid = Int32(fields[0]), let record = first[pid],
        last[pid] == record, UInt32(fields[1]) == record.uid,
        fields[4].trimmingCharacters(in: .whitespaces) == record.name,
        let kib = UInt64(fields[3]), kib <= UInt64.max / 1024
      else { continue }
      let percent = fields[2]
      guard percent.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }),
        let cpu = percent.contains(",")
          ? Double(percent.replacingOccurrences(of: ",", with: ".")) : Double(percent),
        cpu.isFinite && cpu >= 0
      else { continue }
      last.removeValue(forKey: pid)
      result.append(
        ProcessReading(
          id: Identity(pid: pid, start: record.start, unique: 0, version: 0),
          name: record.name, cpu: cpu, resident: kib * 1024, system: record.uid < 500))
    }
    return result
  }
}
