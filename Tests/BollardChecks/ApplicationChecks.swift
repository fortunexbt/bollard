import BollardCore
import Foundation

func applicationChecks() throws {
  let test = PolicyTests()
  let python =
    "/opt/homebrew/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python"
  let runner = test.p(800001, 1, python, ["python3"])
  let server = test.p(800002, runner.pid, python, ["python3", "-m", "http.server"])
  let scripts = Policy.workloads(
    [runner.pid: runner, server.pid: server], listeners: [test.l(8192, server.pid)])
  test.check(
    scripts.count == 1 && scripts[0].section == .servers && scripts[0].kind.name == "Python HTTP"
      && scripts[0].pagePorts == [8192],
    "a Python launched by the same framework runtime keeps its HTTP preview")
  let desktop = "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"
  let service = "/tmp/Codex Computer Use.app/Contents/MacOS/SkyComputerUseService"
  let backend = "/Applications/Tools.app/Contents/MacOS/backend"
  let claude = "/Applications/Claude.app/Contents"
  var all: [Int32: Proc] = [
    810001: test.p(810001, 1, desktop, ["ChatGPT"]),
    810002: test.p(810002, 810001, service, ["SkyComputerUseService"]),
    810003: test.p(810003, 810001, "/bin/zsh", ["zsh", "-c", "node preview.js"]),
    810004: test.p(810004, 810003, test.node, ["node", "preview.js"]),
    810005: test.p(810005, 1, backend, ["backend"]),
    810006: test.p(810006, 810005, backend, ["backend"]),
    810007: test.p(810007, 810005, "/Applications/Tools.app/Contents/Helpers/worker", ["worker"]),
    810008: test.p(810008, 1, "\(claude)/MacOS/Claude", ["Claude"]),
    810009: test.p(810009, 1, "/Applications/Browser.app/Contents/MacOS/Browser", ["Browser"]),
    810010: test.p(
      810010, 810009, "\(claude)/Resources/chrome-native-host", ["chrome-native-host"]),
  ]
  for id in all.keys { all[id]?.memory = 100 }
  var sockets = [Int32(810002), 810005, 810006, 810007, 810010].map {
    Listener(port: 0, pid: $0, transport: .unix, path: "/tmp/\($0).sock", socket: UInt64($0))
  }
  sockets.append(test.l(3000, 810004))
  let open: Set<Int32> = [810001, 810006, 810008, 810009]
  let rows = Policy.workloads(all, listeners: sockets, apps: open)
  test.check(
    Set(rows.filter { $0.section == .apps }.map(\.root.pid)) == open && rows.count == 5,
    "only registered app roots and the independent server are shown")
  test.check(
    rows.flatMap(\.members).map(\.pid).sorted() == all.keys.sorted(),
    "helpers, jobs and app roots are each counted once")
  let host = test.row(rows, 810001)!
  test.check(
    host.blocked != nil && host.members.map(\.pid) == [810001, 810002] && host.listeners.count == 1,
    "the external Codex accessory belongs to its protected desktop host")
  do {
    _ = try StopTarget.resolve("pid:810002", in: rows, listeners: sockets, agents: true)
    fatalError("an accessory PID cannot be used to stop its host")
  } catch is SafetyError {}
  let job = test.row(rows, 810003)!
  test.check(
    try Policy.validate(job, live: all).map(\.pid) == [810003, 810004] && job.pagePorts == [3000],
    "desktop-launched shell previews keep independent controls")
  let menu = test.row(rows, 810006)!
  test.check(
    menu.memory == 300 && menu.listeners.count == 3
      && menu.root.outerBundle == all[810006]?.outerBundle,
    "the registered menu app owns the listeners and memory of its parent service")
  test.check(
    try Policy.validate(menu, live: all).map(\.pid) == [810006],
    "merged service metrics never expand the control tree")
  test.check(
    test.row(rows, 810008)?.members.map(\.pid) == [810008, 810010]
      && test.row(rows, 810009)?.members.map(\.pid) == [810009],
    "the native messaging helper and its socket belong to the exact installed app")

  all[810002]?.parent = 1
  let detached = Policy.workloads(all, listeners: sockets, apps: [810001])
  var accessory = test.row(detached, 810002)!
  test.check(
    accessory.blocked != nil && test.row(detached, 810005)?.blocked != nil,
    "a detached desktop helper and an unregistered Unix-only backend are inspect-only")
  accessory.blocked = nil
  do {
    try Policy.validate(accessory, live: all)
    fatalError("a detached Codex service passed live validation")
  } catch is SafetyError {}

  all[810011] = test.p(810011, 1, "\(claude)/MacOS/Claude", ["Claude"])
  let ambiguous = Policy.workloads(all, listeners: sockets, apps: open.union([810011]))
  test.check(
    test.row(ambiguous, 810008)?.members.count == 1
      && test.row(ambiguous, 810011)?.members.count == 1
      && test.row(ambiguous, 810010)?.blocked != nil,
    "a shared bundle cannot identify which of two app instances owns a detached helper")
  let helper = "\(claude)/Helpers/Renderer"
  let editor: [Int32: Proc] = [
    820001: test.p(820001, 1, "\(claude)/MacOS/Claude", ["Claude"]),
    820002: test.p(820002, 820001, helper, ["Renderer"]),
    820003: test.p(820003, 820002, helper, ["Renderer"]),
    820004: test.p(820004, 820002, "/bin/bash", ["bash", "start.sh"]),
    820005: test.p(820005, 820004, test.node, ["node", "server.js"]),
    820006: test.p(820006, 820002, "\(claude)/Resources/claude", ["claude"]),
    820007: test.p(820007, 820002, helper, ["Renderer"]),
  ]
  let sessions = Policy.workloads(
    editor, listeners: [test.l(9000, 820005)], apps: [820001, 820007])
  test.check(
    test.row(sessions, 820001)?.members.map(\.pid) == [820001, 820002, 820003]
      && test.row(sessions, 820007)?.section == .apps,
    "the protected app includes nested renderers and stops at another registered app")
  test.check(
    test.row(sessions, 820006)?.section == .agents
      && test.row(sessions, 820004)?.members.map(\.pid) == [820004, 820005],
    "a helper's agent session and shell server remain independent")
  test.check(
    Policy.killSet(820001, editor).members.map(\.pid) == [820001],
    "protected renderer accounting does not change the live signal tree")
  let renamed = test.p(830001, 1, "/Applications/Codex Beta.app/Contents/MacOS/Codex", ["Codex"])
  let other = test.p(830002, 1, "/Applications/Studio.app/Contents/MacOS/Studio", ["Studio"])
  let launcher = test.p(830003, other.pid, "/usr/local/bin/tool", ["tool"])
  let serviceJob = test.p(
    830004, launcher.pid, "/usr/local/bin/codex",
    ["codex", "--profile", "dev", "-c", "one=1", "-c", "two=2", "-c", "three=3", "app-server"])
  let before = [renamed.pid: renamed, other.pid: other]
  let appRows = Policy.workloads(before, listeners: [], apps: Set(before.keys))
  let running = before.merging([launcher.pid: launcher, serviceJob.pid: serviceJob]) { a, _ in a }
  let moreRows = Policy.workloads(running, listeners: [], apps: Set(before.keys))
  test.check(
    test.row(appRows, renamed.pid)?.blocked != nil && Policy.protected(renamed),
    "renaming a desktop bundle leaves its executable protected")
  test.check(
    test.row(moreRows, serviceJob.pid)?.sharedHost == true
      && test.row(moreRows, serviceJob.pid)?.blocked != nil
      && test.row(moreRows, other.pid)?.blocked != nil,
    "global options cannot hide services or their supervising apps")
  let regular = test.row(appRows, other.pid)!
  try Policy.validateAppQuit(regular, live: before)
  let terminal = test.p(830021, other.pid, "/bin/zsh", ["-zsh"])
  let interactive = before.merging([terminal.pid: terminal]) { a, _ in a }
  test.check(
    test.row(Policy.workloads(interactive, listeners: [], apps: [other.pid]), other.pid)?.blocked
      != nil
      && (try? Policy.validateAppQuit(regular, live: interactive)) == nil
      && (try? Policy.validate(regular, live: interactive)) == nil,
    "even an unrecognized app with a new interactive session stays open")
  let outer = test.p(830022, 1, "/usr/local/bin/claude", ["claude"])
  let idle = [outer.pid: outer]
  let beforeAgent = test.row(Policy.workloads(idle, listeners: []), outer.pid)!
  for args in [["codex"], ["codex", "app-server"], ["claude", "run"]] {
    let child = test.p(830023, outer.pid, "/usr/local/bin/" + args[0], args)
    let nested = [outer.pid: outer, child.pid: child]
    let separate = Policy.workloads(nested, listeners: [])
    test.check(
      test.row(separate, outer.pid)?.blocked != nil
        && test.row(separate, child.pid)?.section == .agents
        && Policy.killSet(outer.pid, nested).members.map(\.pid) == [outer.pid]
        && (try? Policy.validate(beforeAgent, live: nested)) == nil,
      "a second session stays independent even if it started after the first scan")
  }
  let nodeWrapper = test.p(
    830024, 1, test.node,
    [
      "node", "/opt/node_modules/@openai/codex/bin/codex.js", "exec", "test",
    ])
  let native = test.p(830025, nodeWrapper.pid, "/usr/local/bin/codex", ["codex", "exec", "test"])
  let invocation = [nodeWrapper.pid: nodeWrapper, native.pid: native]
  let wrapped = Policy.workloads(invocation, listeners: [])
  test.check(
    wrapped.count == 1 && wrapped[0].members.count == 2 && wrapped[0].blocked == nil,
    "a package wrapper forwarding its exact invocation is still one session")
  test.check(
    (try? Policy.validateAppQuit(regular, live: running)) == nil
      && (try? Policy.validate(regular, live: running)) == nil, "recheck for new agent descendants")
  let systemRows = Policy.workloads(
    [launcher.pid: launcher], listeners: [test.l(8200, launcher.pid)],
    labels: [launcher.pid: "com.apple.test"])
  var system = test.row(systemRows, launcher.pid)!
  test.check(
    system.section == .system && system.blocked != nil, "a system listener is inspect-only")
  system.blocked = nil
  test.check(
    (try? Policy.validate(system, live: [launcher.pid: launcher])) == nil,
    "system workload validation is independent of the UI")
  let driver = test.p(830005, 820006, "/usr/libexec/safaridriver", ["safaridriver"])
  let connected = editor.merging([driver.pid: driver]) { a, _ in a }
  let session = test.row(
    Policy.workloads(connected, listeners: [], apps: [820001, 820007]), 820006)!
  test.check(
    session.members.contains { $0.pid == driver.pid }
      && !Policy.killSet(820006, connected).members.contains { $0.pid == driver.pid },
    "a protected browser bridge is included for inspection only")
  let tools = "/Applications/Xcode.app/Contents/Developer/Toolchains/X.xctoolchain/usr/bin/"
  let build = test.p(840001, 820006, "/bin/zsh", ["zsh", "-c", "swift build"])
  let driverProc = test.p(840002, build.pid, tools + "swift-build", ["swift-build"])
  let worker = test.p(840003, driverProc.pid, tools + "swift-frontend", ["swift-frontend"])
  let compiling = connected.merging([
    build.pid: build, driverProc.pid: driverProc, worker.pid: worker,
  ]) { a, _ in a }
  let runningBuild = test.row(Policy.workloads(compiling, listeners: []), build.pid)
  test.check(
    runningBuild?.members.map(\.pid) == [840001, 840002, 840003] && runningBuild?.blocked != nil
      && Policy.killSet(build.pid, compiling).members.map(\.pid) == [840001],
    "an agent's protected compiler workers count toward the build and stay outside signal targets")
  print("Application checks passed")
}
