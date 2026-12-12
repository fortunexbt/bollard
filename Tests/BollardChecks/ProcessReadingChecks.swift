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
  print("Process reading checks passed")
}
