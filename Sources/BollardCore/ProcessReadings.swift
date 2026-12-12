import Foundation
import ProcessBridge

/// Read-only process metrics. A kernel name and start time are sufficient for display, never control.
package struct ProcessReading: Identifiable, Hashable, Sendable {
  package let id: Identity
  package let name: String
  package let cpu: Double
  package let resident: UInt64
  package let system: Bool

  package static func snapshot() throws -> [ProcessReading] {
    let before = try Native.table()
    let text: String
    do {
      text = try Native.output("/bin/ps", ["-A", "-o", "pid=,uid=,%cpu=,rss=,ucomm="])
    } catch {
      // Native.output can include the last line of unfiltered process output in its error.
      throw SafetyError("Could not read CPU and memory measurements from ps.")
    }
    let after = try Native.table()
    let rows = reconcile(text, before: before, after: after, user: getuid())
    guard !rows.isEmpty else { throw SafetyError("Process measurements are unavailable.") }
    return rows
  }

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
