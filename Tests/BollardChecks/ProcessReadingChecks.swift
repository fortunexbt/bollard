import BollardCore
import Foundation
import ProcessBridge

func processReadingChecks() throws {
  let test = PolicyTests()
  func entry(
    _ pid: Int32, _ name: String = "worker", uid: UInt32 = 501, start: UInt64 = 1_234_567,
    status: UInt32 = 2
  ) -> DPEntry {
    var item = DPEntry()
    item.pid = pid
    item.uid = uid
    item.start = start
    item.status = status
    withUnsafeMutableBytes(of: &item.comm) { $0.copyBytes(from: name.utf8.prefix(16)) }
    return item
  }
  let table = [
    entry(11, "swift-frontend"), entry(12, "App Helper", uid: 0),
    entry(13, uid: 499, status: 4), entry(14, uid: 500), entry(15, uid: 502),
    entry(16, status: 5), entry(0, uid: 0), entry(17, start: 0), entry(18, "/private/path"),
  ]
  let sample = """
       11   501   237.8   2048   swift-frontend
    12 0  0,5   17   App Helper
    13 499 0 0 worker
    14 500 1.0 10 worker
    15 502 1.0 10 worker
    16 501 1.0 10 worker
    0 0 1.0 10 worker
    17 501 1.0 10 worker
    18 501 1.0 10 /private/path
    11 501 9.0 2048 swift-frontend
    """
  let rows = ProcessReading.reconcile(sample, before: table, after: table, user: 501)
  test.check(rows.map(\.id.pid) == [11, 12, 13], "only live, eligible and distinct PIDs")
  test.check(
    rows[0].name == "swift-frontend" && rows[0].id.start == 1_234_567
      && rows[0].cpu == 237.8 && rows[0].resident == 2 * 1024 * 1024 && !rows[0].system,
    "multicore CPU and resident bytes for the current user")
  test.check(
    rows[1].name == "App Helper" && rows[1].cpu == 0.5 && rows[1].resident == 17 * 1024
      && rows[1].system && rows[2].system && rows[2].resident == 0,
    "system accounts, spaced names, decimal commas and zero readings")

  let first = [entry(21)]
  let valid = "21 501 1.5 200 worker"
  let changes: [[DPEntry]] = [
    [], [entry(21, start: 1_234_568)], [entry(21, uid: 0)], [entry(21, "replacement")],
    [entry(21, status: 5)],
  ]
  for changed in changes {
    test.check(
      ProcessReading.reconcile(valid, before: first, after: changed, user: 501).isEmpty
        && ProcessReading.reconcile(valid, before: changed, after: first, user: 501).isEmpty,
      "missing, reused, re-executed, changed-owner and zombie PIDs are rejected")
  }
  let malformed = """
    21 0 1.0 200 worker
    21 501 1.0 200 other
    21 501 1.0 200 worker private arguments
    21 501 -1.0 200 worker
    21 501 nan 200 worker
    21 501 inf 200 worker
    21 501 1,2.3 200 worker
    21 501 1e2 200 worker
    21 501 1.0 -3 worker
    21 501 1.0 \(UInt64.max / 1024 + 1) worker
    21 501 1.0
    invalid
    """
  test.check(
    ProcessReading.reconcile(malformed, before: first, after: first, user: 501).isEmpty,
    "malformed columns, unsafe names, invalid CPU and RSS overflow are ignored")

  let live = try ProcessReading.snapshot()
  test.check(
    live.contains { $0.id.pid == getpid() && $0.resident > 0 }
      && live.allSatisfy { $0.id.pid > 0 && $0.id.start > 0 && $0.cpu.isFinite && $0.cpu >= 0 }
      && Set(live.map(\.id.pid)).count == live.count,
    "the passive process snapshot includes this executable and only unique live process identities")
  test.check(
    Native.each(0) { $0 }.isEmpty && Native.each(63) { "\($0)" } == (0..<63).map { "\($0)" }
      && Native.each(5000) { "\($0)" } == (0..<5000).map { "\($0)" },
    "a batch read on every core returns one result per index, in order")
  let scan = try Scanner().scan()
  let serial = try Native.snapshot()
  test.check(
    scan.workloads.flatMap(\.members).allSatisfy { p in
      guard let one = serial[p.pid], one.identity == p.identity else { return true }
      return one.path == p.path && one.args == p.args && one.parentUnique == p.parentUnique
    },
    "a first scan on every core reads the records that reading one process at a time does")
  // The table is read a process at a time. The kernel's own record is the oracle, asked only for
  // processes this check knows are settled: it waits for any process that is part-way through exec.
  let link = FileManager.default.temporaryDirectory.appendingPathComponent(
    "bollard-check-\(getpid())/bollard-long-name-fixture")
  try FileManager.default.createDirectory(
    at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: link.deletingLastPathComponent()) }
  try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/bin/sleep")
  var long: pid_t = 0
  var reaped: pid_t = 0
  let sleepArguments = [strdup(link.path), strdup("30"), nil]
  defer { for argument in sleepArguments { free(argument) } }
  guard posix_spawn(&long, link.path, nil, nil, sleepArguments, nil) == 0,
    posix_spawn(&reaped, "/usr/bin/true", nil, nil, [nil], nil) == 0
  else { throw SafetyError("Could not start the process table fixtures.") }
  defer {
    kill(long, SIGKILL)
    waitpid(long, nil, 0)
    waitpid(reaped, nil, 0)
  }
  var exited = siginfo_t()
  waitid(P_PID, id_t(reaped), &exited, WEXITED | WNOWAIT)
  func name<T>(_ value: T) -> String {
    withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  }
  func kernel(_ pid: Int32) -> kinfo_proc? {
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var record = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, 4, &record, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.stride
    else { return nil }
    return record
  }
  var entries: [DPEntry] = []
  for _ in 0..<50 {
    entries = try Native.table()
    if entries.contains(where: { $0.pid == long && name($0.comm) == "bollard-long-nam" }) { break }
    Thread.sleep(forTimeInterval: 0.1)
  }
  test.check(
    entries.allSatisfy { $0.pid > 0 && $0.start > 0 }
      && Set(entries.map(\.pid)).count == entries.count
      && entries.contains { $0.pid == getpid() && name($0.comm) == "BollardChecks" }
      && entries.contains { $0.pid == 1 && $0.uid == 0 && name($0.comm) == "launchd" }
      && entries.contains { $0.pid == reaped && $0.status == 5 },
    "the process table lists this executable, another user's process and a zombie")
  test.check(
    [getpid(), getppid(), 1, long, reaped].allSatisfy { pid in
      guard let e = entries.first(where: { $0.pid == pid }), let k = kernel(pid) else {
        return false
      }
      return name(e.comm) == name(k.kp_proc.p_comm) && e.ppid == k.kp_eproc.e_ppid
        && e.pgid == k.kp_eproc.e_pgid && e.uid == k.kp_eproc.e_ucred.cr_uid
        && e.status == UInt32(k.kp_proc.p_stat) && (e.tty != 0) == (k.kp_eproc.e_tdev != -1)
        && e.start == UInt64(k.kp_proc.p_starttime.tv_sec) * 1_000_000
          + UInt64(k.kp_proc.p_starttime.tv_usec)
    },
    "the process table matches the kernel's record, down to the last character of a long name")
  print("Process reading checks passed")
}
