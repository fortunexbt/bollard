import AppKit
import BollardCore
import Darwin
import Foundation

/// CPU milliseconds this thread spent in `operation`. Wall time says more about what else the Mac
/// is doing than about the scan, and a busy Mac is exactly when the panel gets opened.
func measured<T>(_ operation: () throws -> T) rethrows -> (T, Double) {
  let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
  let value = try operation()
  return (value, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6)
}
func stats(_ values: [Double]) -> [String: Double] {
  let sorted = values.sorted()
  return [
    "median": sorted[sorted.count / 2],
    "p95": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))],
    "min": sorted.first!, "max": sorted.last!,
  ]
}
/// The most memory this process has held so far.
func peakFootprint() -> UInt64 {
  var info = rusage_info_v4()
  _ = withUnsafeMutablePointer(to: &info) {
    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
    }
  }
  return info.ri_lifetime_max_phys_footprint
}
// Before anything else runs, so the peak it reaches is its own.
let restingFootprint = peakFootprint()
let transcriptCache = FileManager.default.temporaryDirectory.appendingPathComponent(
  "bollard-bench-\(UUID().uuidString)")
var transcripts = AgentActivity()
let (_, transcriptRead) = measured { transcripts.update(cache: transcriptCache) }
let transcriptFootprint = peakFootprint()
try? FileManager.default.removeItem(at: transcriptCache)
let scanner = Scanner()
@MainActor func applications() -> Set<Int32> {
  Set(
    NSWorkspace.shared.runningApplications.compactMap { app in
      if app.activationPolicy == .regular { return app.processIdentifier }
      guard app.activationPolicy == .accessory, app.processIdentifier != getpid(),
        let path = app.bundleURL?.path, path.hasSuffix(".app"), !path.contains(".app/"),
        path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
      else { return nil }
      return app.processIdentifier
    })
}
let apps = applications()
let (first, firstScan) = try measured {
  try scanner.scan(apps: apps, titles: true, browserActivity: true)
}
let hosts = first.workloads.filter { $0.sharedHost && $0.name == "Codex app server" }.map(\.id)
var scans = [Double]()
var appLists = [Double]()
var previews = [Double]()
var conversations = [Double]()
var reviews = [Double]()
var screenshots = [Double]()
var chatCount = 0
var shotCount = 0
var lean = [Double]()
var tables = [Double]()
var sockets = [Double]()
var snapshots = [Double]()
var policy = [Double]()
for _ in 0..<15 {
  let (apps, enumeration) = measured { applications() }
  appLists.append(enumeration)
  let (displayed, full) = try measured {
    try scanner.scan(apps: apps, titles: true, browserActivity: true)
  }
  scans.append(full)
  let (_, review) = measured { Review.reasons(for: displayed.workloads, pinned: [], now: .now) }
  reviews.append(review)
  let (_, browsing) = try measured { try scanner.scan(apps: apps, titles: true) }
  previews.append(browsing)
  let (threads, chat) = measured {
    let jobs = Set(
      displayed.workloads.filter {
        $0.section == .servers || $0.section == .commands || $0.section == .background
      }.compactMap(\.threadID))
    return CodexSessions.read(hosts: hosts, jobs: jobs)
  }
  chatCount = threads.count
  conversations.append(chat)
  let (captures, recent) = measured { ProjectCaptures.recent() }
  shotCount = captures.count
  screenshots.append(recent)
  let (_, quiet) = try measured {
    try scanner.scan(sampling: false, apps: apps, titles: true, browserActivity: true)
  }
  lean.append(quiet)
  let (_, table) = try measured { try Native.table() }
  tables.append(table)
  let (held, socket) = try measured { try Native.sockets() }
  sockets.append(socket)
  let (all, snapshot) = try measured { try Native.snapshot() }
  snapshots.append(snapshot)
  let listeners = Policy.owners(held, in: all)
  let (_, classification) = measured { Policy.workloads(all, listeners: listeners, apps: apps) }
  policy.append(classification)
}
let result: [String: Any] = [
  "timestamp": ISO8601DateFormatter().string(from: Date()), "samples": 15,
  "first_scan_cpu_ms": firstScan,
  "transcript_first_read_cpu_ms": transcriptRead,
  "transcript_first_read_peak_mb": Double(transcriptFootprint) / 1e6,
  "resting_mb": Double(restingFootprint) / 1e6,
  "agent_visits": transcripts.visits.count, "agent_shots": transcripts.shots.count,
  "app_enumeration_cpu_ms": stats(appLists),
  "scan_without_browser_attribution_cpu_ms": stats(previews), "review_cpu_ms": stats(reviews),
  "session_lookup_cpu_ms": stats(conversations), "sessions": chatCount,
  "screenshot_listing_cpu_ms": stats(screenshots), "screenshots": shotCount,
  "steady_scan_cpu_ms": stats(scans), "closed_panel_scan_cpu_ms": stats(lean),
  "process_table_cpu_ms": stats(tables),
  "socket_walk_cpu_ms": stats(sockets),
  "uncached_snapshot_cpu_ms": stats(snapshots), "policy_cpu_ms": stats(policy),
  "process_count": first.count,
  "listeners": first.listeners.count, "workloads": first.workloads.count,
]
let data = try JSONSerialization.data(
  withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
print(String(decoding: data, as: UTF8.self))
