import BollardCore
import Foundation

func simulatorChecks() throws {
  let test = PolicyTests()
  let runtime =
    "/private/var/run/example/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 27.0.simruntime/Contents/Resources/RuntimeRoot"
  let base = test.p(899001, 1, runtime + "/sbin/launchd_sim", ["launchd_sim"])
  var app = test.p(
    899002, base.pid, runtime + "/Applications/Example.app/Contents/MacOS/Example", ["Example"])
  var service = test.p(899003, base.pid, runtime + "/usr/sbin/service", ["service"])
  let worker = test.p(899004, app.pid, "/opt/local/worker", ["worker"])
  let other = test.p(899005, 1, runtime + "/sbin/launchd_sim", ["launchd_sim"])
  let key = UUID()
  app.simulatorID = key
  service.simulatorID = key
  app.parentUnique = base.identity.unique
  service.parentUnique = base.identity.unique
  app.threadCount = 1000
  service.threadCount = 12
  app.runnableThreads = 500
  service.runnableThreads = 2
  let all = Dictionary(
    uniqueKeysWithValues: [base, app, service, worker, other].map { ($0.pid, $0) })
  let rows = Policy.workloads(
    all, listeners: [test.l(8412, worker.pid), test.l(8911, service.pid)])
  guard let device = test.row(rows, base.pid) else {
    throw SafetyError("Missing simulator family.")
  }
  test.check(
    rows.count == 2 && device.members.count == 4 && device.ports == [8412, 8911]
      && device.kind.name == "Simulator" && device.name == "iOS 27.0 Simulator"
      && device.pagePorts.isEmpty,
    "one protected family owns each device and all its endpoints")
  test.check(
    device.threads?.complete == false && device.threads?.runnable == 502
      && device.threads?.total == 1012,
    "partial total and runnable samples are distinct")
  test.check(
    device.blocked != nil && !device.canBatchStop && Policy.protected(base)
      && Policy.protected(service) && Policy.protected(app)
      && device.matches("example 899004", alias: ""),
    "runtime applications stay protected, grouped and searchable")
  var invalid = device
  invalid.blocked = nil
  invalid.section = .background
  test.check(
    (try? Policy.validate(invalid, live: all)) == nil,
    "the live launcher cannot be targeted through a stale job")
  test.check(
    Review.reasons(for: rows, pinned: [], now: Date())[device.id]?.contains("runnable") == true,
    "a busy simulator can surface in review without becoming a stop target")
  let fm = FileManager.default
  let home = fm.temporaryDirectory.appendingPathComponent(
    "Bollard Simulator \(UUID())", isDirectory: true)
  let folder = home.appendingPathComponent(
    "Library/Developer/CoreSimulator/Devices/\(key.uuidString)", isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: home) }
  let file = folder.appendingPathComponent("device.plist")
  func write(_ uuid: UUID, _ state: Int) throws {
    let plist: [String: Any] = ["UDID": uuid.uuidString, "name": "Test iPhone", "state": state]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(
      to: file)
  }
  try write(key, 3)
  let info = SimulatorDevice.read(device, home: home)
  test.check(
    info?.id == key && info?.name == "Test iPhone" && info?.stillBooted() == false,
    "a device record needs launch evidence, and a synthetic launcher cannot capture")
  var mixed = device
  mixed.members[1].simulatorID = UUID()
  test.check(
    SimulatorDevice.read(mixed, home: home) == nil,
    "conflicting device tags cannot select a display")
  mixed.members[1].simulatorID = nil
  test.check(
    SimulatorDevice.read(mixed, home: home) == nil,
    "one uncorroborated child cannot select a display")
  try write(UUID(), 3)
  test.check(
    SimulatorDevice.read(device, home: home) == nil,
    "a mismatched device UUID cannot select a display")
  try write(key, 1)
  test.check(
    SimulatorDevice.read(device, home: home) == nil, "a stopped device cannot be previewed")
  let browser = test.p(
    899011, 1, "/opt/playwright/chrome-headless-shell", ["chrome", "--remote-debugging-port=0"])
  var job = Workload(
    root: browser, members: [browser], excluded: [],
    kind: Kind(name: "Headless", icon: "eye", web: true),
    name: "test", listeners: [test.l(50001, browser.pid)], provenance: "test", origin: "test",
    orphan: false,
    section: .servers, cautions: [], blocked: nil, launchdLabel: nil)
  test.check(job.pagePorts.isEmpty, "browser-assigned debugging ports stay out of web previews")
  job.members.append(worker)
  job.listeners.append(test.l(3000, worker.pid))
  test.check(job.pagePorts == [3000], "filter only the browser's own listeners")
  print("Simulator checks passed: device identity, group coverage, thread reporting and protection")
}
