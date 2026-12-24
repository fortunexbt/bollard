import BollardCore
import Foundation

/// Synthetic rows exercise target selection and plan validation without delivering any signal.
func controlChecks() throws {
  let test = PolicyTests()
  func proc(_ pid: Int32, _ parent: Int32, _ name: String, _ args: [String] = []) -> Proc {
    Proc(
      pid: pid, parent: parent, parentUnique: UInt64(parent), path: "/opt/tools/\(name)",
      args: [name] + args)
  }
  func row(_ root: Proc, _ lane: Lane, _ name: String, children: [Proc] = [], port: Int? = nil)
    -> Workload
  {
    let owner = children.last ?? root
    return Workload(
      root: root, members: [root] + children, excluded: [],
      kind: Kind(name: name, icon: "gear"), name: name,
      listeners: port.map { [test.l($0, owner.pid)] } ?? [], provenance: "Test", origin: "Test",
      orphan: false, section: lane, cautions: [], blocked: nil, launchdLabel: nil)
  }
  let server = proc(700001, 1, "node", ["app.js"])
  let worker = proc(700002, server.pid, "node", ["worker.js"])
  let web = row(server, .servers, "Atlas", children: [worker], port: 43210)
  let collision = row(proc(43210, 1, "sleep", ["90"]), .background, "Timer")
  let agent = proc(700003, 1, "codex")
  let helper = proc(700004, agent.pid, "mcpbridge")
  let session = row(agent, .agents, "Session", children: [helper], port: 43211)
  let app = row(proc(700005, 1, "Viewer"), .apps, "Viewer", port: 43212)
  let rows = [web, collision, session, app]

  func target(_ value: String, in choices: [Workload] = [], agents: Bool = true) throws
    -> StopTarget?
  {
    let items = choices.isEmpty ? rows : choices
    return try StopTarget.resolve(
      value, in: items, listeners: items.flatMap(\.listeners), agents: agents)
  }
  func refused(_ value: String, in choices: [Workload] = [], agents: Bool = true) throws {
    do { _ = try target(value, in: choices, agents: agents) } catch is SafetyError { return }
    throw SafetyError("Expected refusal for \(value).")
  }
  for value in [
    "43210", "pid:700002", "700004", "pid:700004", ":43211", "43211", "700003",
    ":43212", "pid:0", "port:65536", "pid:123:456", ":bad",
  ] {
    try refused(value)
  }
  try refused("pid:700003", agents: false)
  try refused("pid:700005", agents: false)
  test.check(try target("pid:700003")?.workload.id == session.id, "explicit agent root PID")
  test.check(try target("Session") == nil, "agent names never target a session")
  test.check(try target("pid:43210")?.workload.id == collision.id, "explicit PID ignores ports")
  test.check(try target(":43210")?.workload.id == web.id, "explicit port ignores PIDs")
  test.check(try target("port:43210")?.port == 43210, "carry requested listener into validation")
  test.check(try target("43210", in: [web])?.workload.id == web.id, "unique bare port")
  test.check(try target("43210", in: [collision])?.workload.id == collision.id, "unique bare PID")
  test.check(try target("atlas")?.workload.id == web.id, "unique exact project name")
  let second = row(proc(700006, 1, "node", ["app.js"]), .servers, "Atlas", port: 43210)
  try refused(":43210", in: [web, second])
  try refused("Atlas", in: [web, second])

  var multi = row(server, .servers, "Multi", port: 43210)
  multi.listeners.append(test.l(43213, server.pid))
  test.check(
    try target(":43210", in: [multi])?.workload.id == server.identity,
    "several ports on one process are still one server")
  let leaf = proc(700009, worker.pid, "node", ["leaf.js"])
  var linear = web
  linear.members.append(leaf)
  linear.listeners += [test.l(43213, leaf.pid), test.l(43214, server.pid)]
  test.check(
    try target("port:43213", in: [linear])?.workload.id == web.id,
    "listeners along a single launcher chain do not widen the stop")
  let sibling = proc(700010, server.pid, "node", ["other.js"])
  let otherLeaf = proc(700011, sibling.pid, "node", ["other-worker.js"])
  var branched = linear
  branched.members += [sibling, otherLeaf]
  branched.listeners.append(test.l(43215, otherLeaf.pid))
  for argument in [":43210", "port:43213", "43214", ":43215"] {
    try refused(argument, in: [branched])
    try refused(argument, in: [branched], agents: false)
  }
  test.check(
    try target("pid:700001", in: [branched])?.workload.id == web.id,
    "an explicit workload root still selects the complete fan-out")
  func accepted(_ targets: [Proc], _ listeners: [Listener]) -> Bool {
    (try? StopTarget.verifyPort(43210, in: web, targets: targets, listeners: listeners)) != nil
  }
  let now = web.members + [sibling]
  test.check(
    accepted(now, web.listeners + [test.l(0, sibling.pid, wildcard: false, .unix)]),
    "a quiet sibling with only local IPC is not a second port owner")
  test.check(
    !accepted(now, web.listeners + [test.l(43213, sibling.pid)]),
    "a new independently listening sibling vetoes a previously unambiguous port")
  test.check(
    !accepted(now, web.listeners + [test.l(43214, sibling.pid, wildcard: false, .udp)]),
    "a separate UDP service also requires an explicit root")
  let external = Listener(port: 43210, address: "::1", pid: second.root.pid, socket: 12345)
  test.check(
    !accepted(web.members, web.listeners + [external]),
    "a new owner of the selected port outside the tree also vetoes the stop")
  var inherited = multi.listeners[0]
  inherited.pid = worker.pid
  var shared = inherited
  shared.pid = sibling.pid
  let owners = Policy.owners(
    multi.listeners + [inherited, shared],
    in: Dictionary(uniqueKeysWithValues: now.map { ($0.pid, $0) }))
  try StopTarget.verifyPort(43210, in: multi, targets: now, listeners: owners)
  var rebound = web.listeners[0]
  rebound.socket += 1
  test.check(!accepted(web.members, [rebound]), "the selected socket must not have been reopened")
  var reused = worker
  reused.identity = Identity(pid: worker.pid, start: 2, unique: 8, version: 2)
  test.check(
    !accepted([server, reused], web.listeners),
    "the selected listener's original generation is still required")

  let original = [server.pid: server, worker.pid: worker]
  var service = web
  service.launchdLabel = "dev.bollard.check"
  let valid = [server.pid: "dev.bollard.check"]
  test.check(
    try Controller.reviewedService(service, live: original, labels: valid) == "dev.bollard.check",
    "one current user service label")
  for replaced in [
    [:], [server.pid: "dev.bollard.other"], [worker.pid: "dev.bollard.check"],
    [server.pid: "dev.bollard.check", worker.pid: "dev.bollard.check"],
  ] {
    do {
      _ = try Controller.reviewedService(service, live: original, labels: replaced)
      throw SafetyError("A changed label was accepted.")
    } catch let error as SafetyError where error.message.contains("launch service changed") {}
  }
  let approved = try Controller.reviewedTargets(web, live: original)
  test.check(approved.map(\.identity) == web.members.map(\.identity), "unchanged reviewed workload")
  test.check(
    try Controller.reviewedTargets(web, live: original, forRestart: true).count == 2,
    "restart includes exactly the reviewed processes")
  var command = web
  command.section = .commands
  test.check(
    (try? Controller.reviewedTargets(command, live: original)) == nil
      && (try? Controller.reviewedTargets(command, live: original, forRestart: true))?.count == 2,
    "a reviewed restart does not grant bulk control of an agent command")
  let grown = proc(700007, worker.pid, "node", ["new.js"])
  let covered = proc(700008, worker.pid, "codex", ["app-server"])
  for change in 0..<10 {
    var live = original
    switch change {
    case 0: live[grown.pid] = grown
    case 1: live[covered.pid] = covered
    case 2: live[worker.pid] = nil
    case 3: live[worker.pid]?.parentUnique += 1
    case 4: live[worker.pid]?.responsible = agent.pid
    case 5: live[server.pid]?.cwd = "/tmp/elsewhere"
    case 6: live[worker.pid]?.codexThread = UUID()
    case 7: live[worker.pid]?.status = 4
    case 8: live[worker.pid] = proc(worker.pid, server.pid, "node", ["changed.js"])
    default: live[worker.pid]?.uid += 1
    }
    test.check(
      (try? Controller.reviewedTargets(web, live: live)) == nil,
      "changed review evidence refused, case \(change)")
    test.check(
      (try? Controller.reviewedTargets(web, live: live, forRestart: true)) == nil,
      "changed restart evidence refused, case \(change)")
  }
  // npm blanks its arguments and writes a title moments after it starts, without an exec.
  let npm = proc(server.pid, 1, "node", ["/opt/homebrew/bin/npm", "run", "dev"])
  let early = row(npm, .servers, "Atlas", children: [worker], port: 43210)
  func retitled(_ args: [String], version: Int32 = 1, forRestart: Bool) -> Bool {
    let now = Proc(
      pid: npm.pid, parent: 1, version: version, parentUnique: 1, path: npm.path, args: args)
    return
      (try? Controller.reviewedTargets(
        early, live: [npm.pid: now, worker.pid: worker], forRestart: forRestart)) != nil
  }
  for forRestart in [false, true] {
    let action = forRestart ? "restart" : "bulk stop"
    test.check(
      retitled(["npm", "", "", ""], forRestart: forRestart)
        && retitled(["npm run dev", "", "", ""], forRestart: forRestart),
      "a \(action) accepts an npm server seen before it renamed itself")
    test.check(
      !retitled(["npm run dev", "", "", ""], version: 2, forRestart: forRestart)
        && !retitled(["npm", "run", "other", ""], forRestart: forRestart),
      "a \(action) still refuses a new program or another command")
  }
  let attached = row(helper, .background, "Helper")
  test.check(
    (try? Controller.reviewedTargets(attached, live: [agent.pid: agent, helper.pid: helper]))
      == nil,
    "a covered agent helper cannot be treated as an independent job")
  test.check(
    (try? Policy.validate(attached, live: [agent.pid: agent, helper.pid: helper])) == nil,
    "revalidate direct agent helpers on individual actions too")
  var orphan = attached
  var detached = helper
  detached.parent = 1
  orphan.root = detached
  orphan.members = [detached]
  orphan.orphan = true
  orphan.formerAgent = agent.identity
  test.check(
    (try? Controller.reviewedTargets(orphan, live: [agent.pid: agent, helper.pid: detached]))
      == nil,
    "an owner that is still present blocks cleanup")
  print("Control checks passed: exact targets, agent isolation, reviewed tree and owner changes")
}
