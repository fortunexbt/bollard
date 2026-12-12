import BollardCore
import Foundation

func workspaceChecks() throws {
  try verifyCPUTime()
  try siteChecks()
  try mixedSiteChecks()
  try captureChecks()
  try agentChecks()
  try claudeDesktopChecks()
  try codexChecks()
  try t3Checks()
  try simulatorChecks()
  let test = PolicyTests()
  let now = Date()
  let born = UInt64(now.addingTimeInterval(-3600).timeIntervalSince1970 * 1e6)
  func proc(_ pid: Int32, _ parent: Int32, _ name: String, _ args: [String] = []) -> Proc {
    Proc(
      pid: pid, parent: parent, start: born, parentUnique: UInt64(parent),
      path: "/opt/tools/\(name)", args: [name] + args)
  }
  var agent = proc(678901, 1, "claude")
  var helper = proc(678902, agent.pid, "bollard", ["--mcp"])
  let runner = proc(678903, agent.pid, "npm", ["exec", "chrome-devtools-mcp"])
  var child = proc(678904, runner.pid, "node")
  let shared = Workload(
    root: agent, members: [agent, helper, runner, child], excluded: [],
    kind: Kind(name: "Claude Code", icon: "sparkles"), name: "atlas", listeners: [],
    provenance: "Terminal", origin: "Terminal", orphan: false, section: .agents, cautions: [],
    blocked: nil, launchdLabel: nil)
  test.check(
    shared.helpers.count == 2 && shared.helpers.last?.members.count == 2,
    "one helper per direct branch, including descendants")
  test.check(!shared.canBatchStop, "agent sessions cannot enter cleanup")
  test.check(shared.matches("atlas 678904", alias: "test"), "a helper PID finds its session")
  test.check(
    shared.matches("Atlas PID:678904", alias: "test"), "a qualified helper PID finds its session")
  test.check(!shared.matches("port:678904", alias: "test"), "ports never match a helper PID")
  test.check(!shared.matches(":678904", alias: "test"), "port searches do not hit PIDs")
  test.check(shared.matches("atlas chrome-devtools-mcp", alias: ""), "find a session by its helper")
  child.codexThread = UUID()
  var tagged = shared
  tagged.members = [runner, child]
  test.check(tagged.threadID == child.codexThread, "an unambiguous thread can identify a subtree")
  helper.codexThread = UUID()
  tagged.members.append(helper)
  test.check(tagged.threadID == nil, "shared sessions do not invent a thread ID")

  var ownership = AgentOwnership()
  var rows = [shared]
  ownership.update(&rows, live: [agent.pid: agent, helper.pid: helper], now: now)
  helper.parent = 1
  var left = shared
  left.root = helper
  left.lead = helper
  left.members = [helper]
  left.section = .background
  left.orphan = true
  rows = [left]
  ownership.update(&rows, live: [helper.pid: helper], now: now)
  test.check(
    rows[0].formerAgent == agent.identity && rows[0].formerAgentName == "Claude Code",
    "witnessed reparenting retains the original agent identity")
  test.check(!rows[0].autoCleanCandidate(at: now), "recently detached helpers have a grace period")
  let later = now.addingTimeInterval(61)
  helper.activity.record(cpu: nil, threads: 2, at: now)
  helper.activity.record(cpu: 0.1, threads: 2, at: later)
  helper.threadCount = 2
  helper.runnableThreads = 0
  left = rows[0]
  left.members = [helper]
  test.check(left.autoCleanCandidate(at: later), "verified quiet orphaned helper is eligible")
  test.check(
    !left.autoCleanCandidate(at: later.addingTimeInterval(47)), "cleanup requires a current sample")
  test.check(
    !helper.activity.stillQuiet(cpuThen: 0, cpuNow: 9_000_000, now: later.addingTimeInterval(1)),
    "fresh activity vetoes the reviewed cleanup")
  test.check(
    Review.reasons(for: [left], pinned: [left.id], now: later).isEmpty,
    "pins keep even known leftovers out of automatic cleanup")
  func afterExit(_ branch: Proc, owner: Proc, descendants: [Proc] = []) -> Workload {
    var tracking = AgentOwnership()
    var source = shared
    source.members = [agent, branch] + descendants
    var observed = [source]
    var live = Dictionary(
      uniqueKeysWithValues: ([owner, branch] + descendants).map { ($0.pid, $0) })
    tracking.update(&observed, live: live, now: now)
    var orphan = branch
    orphan.parent = 1
    live[owner.pid] = nil
    live[branch.pid] = orphan
    var job = shared
    job.root = orphan
    job.lead = orphan
    job.members = [orphan] + descendants
    job.section = .background
    job.orphan = true
    observed = [job]
    tracking.update(&observed, live: live, now: now)
    return observed[0]
  }
  var attached = helper
  attached.parent = agent.pid
  for unique in [UInt64(0), agent.identity.unique + 1] {
    var uncertain = attached
    uncertain.parentUnique = unique
    let result = afterExit(uncertain, owner: agent)
    test.check(
      result.formerAgent == nil && !result.autoCleanCandidate(at: later),
      "a matching parent PID cannot replace verified ancestry")
  }
  var replaced = agent
  replaced.identity = Identity(
    pid: agent.pid, start: born, unique: agent.identity.unique, version: 2)
  test.check(
    afterExit(attached, owner: replaced).formerAgent == nil,
    "a different generation cannot stand in for the agent")
  test.check(
    afterExit(attached, owner: proc(agent.pid, 1, "worker")).formerAgent == nil,
    "a non-agent cannot establish ownership")
  let wrapper = afterExit(runner, owner: agent)
  test.check(
    wrapper.knownHelper && wrapper.detachedSince == now,
    "a direct runner that names its MCP package remains recognizable")
  var supervisor = proc(678905, agent.pid, "supervisor")
  supervisor.activity = helper.activity
  var nested = helper
  nested.parent = supervisor.pid
  nested.parentUnique = supervisor.identity.unique
  var branch = afterExit(supervisor, owner: agent, descendants: [nested])
  test.check(
    branch.formerAgent == agent.identity && branch.detachedSince == nil,
    "unknown direct children retain their origin but receive no cleanup eligibility")
  branch.detachedSince = now
  test.check(
    !branch.knownHelper && !branch.autoCleanCandidate(at: later),
    "a quiet MCP descendant cannot qualify an unrelated supervisor for Auto Clean")
  for index in 0..<14 {
    var changed = left
    switch index {
    case 0: changed.blocked = "Protected"
    case 1: changed.launchdLabel = "org.test"
    case 2: changed.listeners = [test.l(9000, helper.pid)]
    case 3: changed.section = .commands
    case 4: changed.members[0].status = 4
    case 5: changed.excluded = [agent]
    case 6: changed.formerAgent = nil
    case 7: changed.root.parent = agent.pid
    case 8: changed.members = [proc(678902, 1, "worker")]
    case 9: changed.members[0].hasTerminal = true
    case 10: changed.members[0].t3Terminal = true
    case 11: changed.members[0].runnableThreads = 1
    case 12: changed.members[0].runnableThreads = nil
    default:
      changed.members[0].activity.record(cpu: 61, threads: 4, at: later.addingTimeInterval(2))
    }
    test.check(
      !changed.autoCleanCandidate(at: later), "changed evidence disqualifies cleanup \(index)")
  }
  var busy = Activity()
  busy.record(cpu: nil, threads: 10, at: now)
  for n in 1...3 {
    busy.record(cpu: 98, threads: 10 + n * 20, at: now.addingTimeInterval(Double(n) * 10))
    if n < 3 { test.check(busy.warning == nil, "a brief spike does not imply runaway activity") }
  }
  test.check(
    busy.growth == 60 && busy.busyFor == 30 && busy.warning != nil,
    "sustained load and repeated thread growth detected")
  busy.record(cpu: 98, threads: 90, at: now.addingTimeInterval(180))
  test.check(busy.warning == nil && busy.busyFor == 0, "sleep and sampling gaps reset evidence")
  var growing = Activity()
  let mib: UInt64 = 1024 * 1024
  for (i, value) in [120, 650, 651, 652, 705, 793].enumerated() {
    growing.record(
      cpu: 0.01, threads: 3, memory: UInt64(value) * mib,
      at: now.addingTimeInterval(Double(i * 15)))
    if i < 5 { test.check(growing.warning == nil, "one large allocation is not repeated growth") }
  }
  test.check(
    growing.warning != nil && growing.memoryGrowth == 673 * mib && growing.quietFor == 0,
    "repeated memory growth is visible even on an idle process")
  growing.record(cpu: 0.01, threads: 3, memory: 150 * mib, at: now.addingTimeInterval(80))
  test.check(growing.warning == nil, "released memory clears the growth warning")
  growing.record(cpu: 0.01, threads: 3, memory: 150 * mib, at: now.addingTimeInterval(145))
  test.check(
    growing.memoryGrowth == 0 && growing.quietFor >= 60, "stable memory allows a new quiet period")
  growing.record(cpu: 0.01, threads: 4, memory: 150 * mib, at: now.addingTimeInterval(146))
  test.check(growing.quietFor == 0, "a new thread interrupts quiet evidence")
  var other = shared
  other.projectDirectory = "/tmp/wt/atlas"
  test.check(
    other.projectKey != shared.projectKey, "same repository in different worktrees stays separate")

  let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let folder = home.appendingPathComponent(".claude/sessions")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let session = UUID()
  let titleDir = home.appendingPathComponent(".codex")
  try FileManager.default.createDirectory(at: titleDir, withIntermediateDirectories: true)
  let titles = titleDir.appendingPathComponent("session_index.jsonl")
  try """
  {"id":"\(session)","thread_name":"Old title"}
  {"id":"\(UUID())","thread_name":"Unrelated"}
  {"id":"\(session)","thread_name":"Inspect   design"}
  {"id":
  """.write(to: titles, atomically: true, encoding: .utf8)
  var index = ThreadTitles()
  test.check(
    index.update(ids: [session], at: now, home: home) == [session: "Inspect design"],
    "only current thread titles are resolved, the latest name wins")
  test.check(
    index.update(ids: [], at: now, home: home).isEmpty,
    "no stale thread titles after a host exits")
  let daemon = proc(678951, 1, "op", ["daemon"])
  test.check(Policy.protected(daemon), "a detached account service stays running")
  let app = proc(678952, 1, "Sample")
  let socket = Listener(port: 0, pid: app.pid, transport: .unix, path: "/tmp/example.sock")
  let observed = Policy.workloads(
    [app.pid: app, daemon.pid: daemon],
    listeners: [socket, test.l(5010, app.pid, .udp), test.l(5020, daemon.pid, .udp)],
    apps: [app.pid])
  test.check(
    observed.first(where: { $0.id == app.identity })?.listeners.count == 2,
    "open apps retain non-TCP endpoints")
  test.check(
    observed.first(where: { $0.id == daemon.identity })?.blocked != nil,
    "account UDP listeners are inspect only")
  let file = folder.appendingPathComponent("\(agent.pid).json")
  try """
  {"pid":\(agent.pid),"sessionId":"\(session)","startedAt":\(born/1000+1200),"status":"idle"}
  """.write(to: file, atomically: true, encoding: .utf8)
  test.check(
    AgentSession.read(agent, at: now, home: home)?.id == session, "matching Claude session")
  agent.identity = Identity(pid: agent.pid, start: born + 120_000_000, unique: 8, version: 1)
  test.check(AgentSession.read(agent, at: now, home: home) == nil, "stale session file is ignored")
  print("Workspace checks passed: helper ownership, activity, cleanup, search and session identity")
}

private func siteChecks() throws {
  let test = PolicyTests()
  let agent = test.p(902001, 1, "/opt/codex", ["codex", "app-server"])
  let npm = test.p(902002, agent.pid, test.node, ["npm run preview"])
  let vite = test.p(
    902003, npm.pid, test.node,
    ["node", "/demo/node_modules/.bin/vite", "preview", "--port", "4191"])
  let node = test.p(902004, agent.pid, test.node, ["node", "./artwork.mjs"])
  let mcp = test.p(902005, agent.pid, test.node, ["npm exec chrome-devtools-mcp@1.2.3"])
  let wrangler = test.p(
    902006, agent.pid, test.node,
    ["node", "/demo/node_modules/.bin/wrangler", "dev", "--port", "8791"])
  let worker = test.p(
    902007, wrangler.pid, "/usr/local/bin/workerd",
    ["workerd", "serve", "--socket-addr=entry=127.0.0.1:8791", "--inspector-addr=127.0.0.1:9229"])
  let data = test.p(902008, 1, "/usr/local/bin/postgres", ["postgres"])
  let helper = test.p(902009, agent.pid, test.node, ["node", "index.js", "--mcp"])
  let table = Dictionary(
    uniqueKeysWithValues: [agent, npm, vite, node, mcp, wrangler, worker, data, helper].map {
      ($0.pid, $0)
    })
  let listeners = [
    test.l(4191, vite.pid), test.l(5672, node.pid), test.l(60701, wrangler.pid),
    test.l(8791, worker.pid), test.l(9229, worker.pid), test.l(5432, data.pid),
    test.l(5678, helper.pid),
  ]
  let workloads = Policy.workloads(table, listeners: listeners, checkout: { _ in nil })
  let ports = workloads.flatMap(\.pagePorts).sorted()
  test.check(
    ports == [4191, 5672, 8791],
    "actual page ports without inspector, MCP, DB or control sockets: \(ports)")
  let host = workloads.first(where: { $0.root.pid == agent.pid })
  test.check(
    host?.helpers.count == 2 && host?.blocked != nil, "only real helpers remain on the host")
  test.check(
    Policy.killSet(agent.pid, table).members.map(\.pid) == [agent.pid, mcp.pid, helper.pid],
    "a direct job is never part of an agent stop")
  guard let site = workloads.first(where: { $0.id == npm.identity }) else {
    throw SafetyError("Missing server")
  }
  let members = try Policy.validate(site, live: table)
  test.check(
    Set(members.map(\.pid)) == [npm.pid, vite.pid], "stop scope limited to the requested dev server"
  )
  var changed = site
  changed.listeners[0].address = "192.168.10.1"
  test.check(changed.url == nil, "a LAN-only address must not be opened on localhost")
  test.check(
    site.matches("codex :4191", alias: site.name), "multiple search terms match the same row")
  test.check(!site.matches(":419", alias: site.name), "explicit port search must be exact")
  test.check(site.matches("port:4191", alias: site.name), "a qualified port finds its listener")
  test.check(!site.matches("pid:4191", alias: site.name), "a qualified PID cannot match a port")
  test.check(
    PreviewShelf.localRoute("localhost:4191/folio#edit", scheme: "https")?.absoluteString
      == "https://localhost:4191/folio#edit", "abbreviated routes use the server scheme")
  for address in [
    "https://example.com:4191", "localhost:4191/?secret=x", "127.0.0.1:4191/#/cb?access_token=x",
    "http://user:pass@127.0.0.1:4191/", "file:///etc/hosts", "/tmp/example.png", ":0/check",
    "127.0.0.1:123456/", "localhost:4191\\@example.com/test",
  ] {
    test.check(PreviewShelf.localRoute(address) == nil, "invalid pasted address was accepted")
  }
}

private func mixedSiteChecks() throws {
  let test = PolicyTests()
  let shell = test.p(903001, 1, "/bin/sh", ["sh", "-c", "start-services & wait"])
  for reverse in [false, true] {
    let vite = test.p(
      reverse ? 903010 : 903002, shell.pid, test.node,
      ["node", "/demo/node_modules/.bin/vite", "--https", "--port=4191"])
    let redis = test.p(
      reverse ? 903002 : 903010, shell.pid, "/usr/local/bin/redis-server", ["redis-server"])
    let http = test.p(903003, shell.pid, test.python, ["python3", "-m", "http.server", "8000"])
    let script = test.p(903004, shell.pid, test.node, ["node", "--inspect", "custom.mjs"])
    let driver = test.p(903005, shell.pid, "/usr/local/bin/chromedriver", ["chromedriver"])
    let mcp = test.p(903006, shell.pid, test.node, ["node", "tool.js", "--mcp"])
    let inspector = test.p(903007, shell.pid, test.node, ["node", "--inspect=0", "custom.mjs"])
    let wrangler = test.p(
      903008, shell.pid, test.node, ["node", "/demo/node_modules/.bin/wrangler", "dev"])
    let worker = test.p(
      903009, wrangler.pid, "/usr/local/bin/workerd",
      ["workerd", "serve", "--socket-addr=entry=127.0.0.1:8791"])
    let all = [shell, vite, redis, http, script, driver, mcp, inspector, wrangler, worker]
    let table = Dictionary(uniqueKeysWithValues: all.map { ($0.pid, $0) })
    let listeners = [
      test.l(4191, vite.pid), test.l(55555, vite.pid), test.l(6379, redis.pid),
      test.l(8000, http.pid), test.l(3999, script.pid), test.l(9229, script.pid),
      test.l(9515, driver.pid), test.l(2999, mcp.pid), test.l(54321, inspector.pid),
      test.l(55556, wrangler.pid), test.l(8791, worker.pid), test.l(55557, worker.pid),
    ]
    let rows = Policy.workloads(table, listeners: listeners, checkout: { _ in nil })
    guard var row = test.row(rows, shell.pid) else { throw SafetyError("Missing mixed wrapper.") }
    test.check(
      rows.count == 1 && row.pagePorts == [3999, 4191, 8000, 8791],
      "each branch owns its page and control ports regardless of PID order: \(row.pagePorts)")
    test.check(
      row.inferredPage(port: 3999) && !row.inferredPage(port: 4191)
        && !row.inferredPage(port: 8000) && !row.inferredPage(port: 8791),
      "a confirmed sibling never promotes an unknown TCP server")
    test.check(
      row.pageURL(port: 4191)?.scheme == "https" && row.pageURL(port: 8000)?.scheme == "http"
        && row.pageURL(port: 3999)?.scheme == "http" && row.pageURL(port: 6379) == nil,
      "HTTPS and browser eligibility are properties of individual endpoints")
    row.listeners.append(Listener(port: 8000, address: "::1", pid: http.pid))
    test.check(row.pagePorts == [3999, 4191, 8000, 8791], "dual-stack twins share one page")
    var cached = [row]
    Workload.preparePages(
      &cached, listeners: row.listeners + [Listener(port: 8000, address: "::1", pid: 904000)])
    test.check(
      cached[0].pagePorts == [3999, 4191, 8791],
      "different owners in separate workloads cannot share a localhost link")
    row.listeners.append(Listener(port: 3999, address: "::1", pid: redis.pid))
    test.check(row.pageURL(port: 3999) == nil, "localhost cannot choose between distinct owners")
    row.members[0].parent = row.members[0].pid
    test.check(row.pagePorts.isEmpty, "a malformed process cycle fails closed")
  }
}

/// A wrong Mach timebase would make even a saturated worker look quiet on Apple silicon.
private func verifyCPUTime() throws {
  let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
  guard let before = Native.usage(getpid()) else { throw SafetyError("Missing CPU sample.") }
  while clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start < 25_000_000 {}
  guard let after = Native.usage(getpid()), after.cpu >= before.cpu else {
    throw SafetyError("Non-monotonic CPU sample.")
  }
  let duration = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start
  let ratio = Double(after.cpu - before.cpu) / Double(duration)
  guard after.memory > 0, after.resident > 0 else { throw SafetyError("Missing footprint or RSS.") }
  guard (0.90...1.10).contains(ratio) else {
    throw SafetyError("Process CPU time differs from the process clock by a factor of \(ratio).")
  }
}
