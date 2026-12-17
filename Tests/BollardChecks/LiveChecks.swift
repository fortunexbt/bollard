import BollardCore
import Foundation

func nodeForChecks() throws -> String {
  let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
  let search =
    path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
  for directory in search where directory.hasPrefix("/") {
    let node = URL(fileURLWithPath: directory).appendingPathComponent("node").path
    if FileManager.default.isExecutableFile(atPath: node) { return node }
  }
  throw SafetyError("BollardChecks needs Node.js on PATH for its disposable test servers.")
}

private func require(_ condition: Bool, _ message: @autoclosure () -> String, line: Int = #line)
  throws
{
  if !condition { throw SafetyError("LiveChecks.swift:\(line): \(message())") }
}

private final class Fixtures {
  let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("bollard-check-\(UUID().uuidString)")
  private var children: [Process] = []

  init() throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  }

  func spawn(_ path: String, _ arguments: [String]) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.currentDirectoryURL = dir
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    children.append(process)
    return process
  }

  func cleanup() {
    let live = try? Native.snapshot()
    for child in children where child.isRunning {
      if let p = live?[child.processIdentifier], p.parent == getpid() {
        try? Native.signal(p, SIGKILL)
      } else {
        child.terminate()
      }
    }
    try? FileManager.default.removeItem(at: dir)
  }
}

/// Creates its own disposable servers, stops them, and proves siblings survive.
func liveChecks() throws {
  let fixtures = try Fixtures()
  defer { fixtures.cleanup() }
  let dir = fixtures.dir
  let js = dir.appendingPathComponent("server.js")
  try "require('http').createServer((q,s)=>s.end('Bollard test')).listen(0,'127.0.0.1');".write(
    to: js, atomically: true, encoding: .utf8)
  let stubborn = dir.appendingPathComponent("stubborn.py")
  try """
  import signal, http.server
  signal.alarm(90)
  signal.signal(signal.SIGTERM, signal.SIG_IGN)
  http.server.HTTPServer(('127.0.0.1', 0), http.server.BaseHTTPRequestHandler).serve_forever()
  """.write(to: stubborn, atomically: true, encoding: .utf8)
  // Each server is its own child of this process, which Bollard treats as the observer: three
  // sibling workloads under one parent that must survive all of them.
  let node = try nodeForChecks()
  let servers = try [
    (node, "server.js"), (node, "server.js"),
    ("/usr/bin/python3", "stubborn.py"),
  ].map { try fixtures.spawn($0.0, [$0.1]) }
  let pids = Set(servers.map(\.processIdentifier))
  let worker = try fixtures.spawn("/bin/sleep", ["90"])
  let thread = UUID()
  let tagged = Process()
  // macOS omits the environment for platform binaries, including /bin/sleep.
  tagged.executableURL = URL(fileURLWithPath: node)
  let taggedArguments = ["-e", "setTimeout(()=>{},90000)", "--", "--prefix", "", "after", ""]
  tagged.arguments = taggedArguments
  tagged.environment = [
    "BOLLARD_FIXTURE": "never include this in argv", "CODEX_THREAD_ID": thread.uuidString,
  ]
  try tagged.run()
  defer { if tagged.isRunning { tagged.terminate() } }
  let taggedProc = try Native.snapshot()[tagged.processIdentifier]
  try require(
    taggedProc?.codexThread == thread
      && taggedProc?.args == [node] + taggedArguments,
    "keep interior and trailing empty arguments separate from thread metadata")
  let scanner = Scanner()
  var rows: [Workload] = []
  for _ in 0..<100 {
    let scan = try scanner.scan()
    rows = scan.workloads.filter { $0.root.parent == getpid() && pids.contains($0.root.pid) }
    if rows.count == 3 && rows.allSatisfy({ !$0.ports.isEmpty }) { break }
    Thread.sleep(forTimeInterval: 0.2)
  }
  try require(
    rows.count == 3, "All three fixture servers must be discovered, found \(rows.map(\.name))")
  try require(
    rows.filter { $0.root.base.hasPrefix("python") }.count == 1,
    "roots: \(rows.map { ($0.root.base, $0.root.comm, $0.root.path, $0.kind.name) })")
  let nodes = rows.filter { $0.root.base == "node" }
  let python = rows.first { $0.root.base.hasPrefix("python") }!
  try require(
    nodes.count == 2 && rows.allSatisfy { $0.blocked == nil && $0.cautions.isEmpty },
    "fixtures must be stoppable: \(rows.map { ($0.root.base, $0.root.path, $0.cautions, $0.blocked ?? "") })"
  )
  try require(rows.allSatisfy { $0.section == .servers }, "fixtures are servers")
  let a = nodes[0]
  let b = nodes[1]
  let reused = Proc(
    pid: a.root.pid, parent: a.root.parent, start: a.root.identity.start + 1,
    unique: a.root.identity.unique, path: a.root.path, args: a.root.args)
  var staleRejected = false
  do { try Native.signal(reused, SIGTERM) } catch { staleRejected = true }
  try require(staleRejected, "Stale identity accepted")
  let stopped = try Controller.stop(a, .terminate)
  try require(stopped.done && stopped.signalled.count == 1, "SIGTERM stops a node server")
  try require(try Native.snapshot()[b.root.pid]?.identity == b.id, "Sibling was touched")
  let survivors = try Native.sockets()
  try require(survivors.contains { $0.pid == b.root.pid }, "Sibling listener was lost")
  let ignored = try Controller.stop(python, .terminate)
  try require(
    !ignored.done && ignored.remaining.map(\.pid) == [python.root.pid],
    "SIGTERM-ignoring server is reported as still running")
  guard
    let background = try scanner.scan().workloads.first(where: {
      $0.root.pid == worker.processIdentifier && $0.root.parent == getpid()
        && $0.section == .background
    })
  else { throw SafetyError("Missing background worker fixture.") }
  var blocked = python
  blocked.blocked = "Blocked fixture"
  var wrongLane = b
  wrongLane.section = .agents
  let mixed = Controller.stopAll([background, background, a, blocked, wrongLane])
  try require(mixed.count == 4, "one result per distinct reviewed workload")
  guard case .failure(let refusal) = mixed[blocked.id], refusal.message == blocked.blocked else {
    throw SafetyError("Missing or incorrect refusal for a blocked row.")
  }
  let workerOutcome = try mixed[background.id]?.get()
  try require(workerOutcome?.done == true, "batch stops the selected background worker")
  for w in [a, wrongLane] {
    guard case .failure = mixed[w.id] else {
      throw SafetyError("Expected refusal for \(w.name) (\(w.root.pid)).")
    }
  }
  var missing = b
  missing.members = []
  var attached = b
  attached.section = .background
  attached.listeners = []
  attached.orphan = true
  attached.formerAgent = a.id
  for w in [missing, attached] {
    guard case .failure = Controller.stopAll([w])[w.id] else {
      throw SafetyError("Unverified workload was accepted.")
    }
  }
  var moved = b
  moved.members.append(python.root)
  guard case .failure = Controller.stopAll([moved])[moved.id] else {
    throw SafetyError("Batch accepted a still-running member outside the validated tree.")
  }
  let after = try Native.snapshot()
  try require(
    after[b.root.pid]?.identity == b.id && after[python.root.pid]?.identity == python.id,
    "Refusals must leave both fixtures running")
  let killed = try Controller.stop(python, .kill)
  try require(killed.done, "SIGKILL ends it")
  let forced = try Controller.stop(b, .kill)
  try require(forced.done, "Force quit the second node server")
  var exitedRejected = false
  do { _ = try Controller.stop(b, .terminate) } catch { exitedRejected = true }
  try require(exitedRejected, "Stopping an exited workload must fail")
  print(
    "Live checks passed: three fixture servers; stale identity rejected; SIGTERM stop; SIGTERM-ignoring server reported, then force quit; siblings survived"
  )
}

/// A user launch agent, a scripted .app bundle and a stop-all run, each with its own fixture.
func serviceChecks() throws {
  let uid = getuid()
  let fixtures = try Fixtures()
  defer { fixtures.cleanup() }
  let dir = fixtures.dir
  let label = "com.fortunexbt.bollard.check.\(UUID().uuidString)"
  let plist = dir.appendingPathComponent("\(label).plist")
  var loaded = false
  defer { if loaded { try? Controller.unloadLaunchAgent(label) } }
  // 1. launchd: a disposable agent must show its label and unload for good.
  try """
  <?xml version="1.0" encoding="UTF-8"?>
  <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
  <plist version="1.0"><dict>
  <key>Label</key><string>\(label)</string>
  <key>ProgramArguments</key><array><string>/usr/bin/python3</string><string>-m</string><string>http.server</string><string>0</string><string>--bind</string><string>127.0.0.1</string></array>
  <key>WorkingDirectory</key><string>\(dir.path)</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  </dict></plist>
  """.write(to: plist, atomically: true, encoding: .utf8)
  _ = try Native.output("/bin/launchctl", ["bootstrap", "gui/\(uid)", plist.path], timeout: 10)
  loaded = true
  let scanner = Scanner()
  var agent: Workload?
  for _ in 0..<50 {
    agent = try scanner.scan().workloads.first { $0.launchdLabel == label && !$0.ports.isEmpty }
    if agent != nil { break }
    Thread.sleep(forTimeInterval: 0.2)
  }
  try require(
    agent?.launchdLabel == label,
    "launch agent discovered with its label: \(String(describing: agent?.launchdLabel))")
  try require(
    agent?.blocked == nil && agent?.cautions.first?.contains("launchd may restart it") == true,
    "launchd caution: \(agent?.cautions ?? [])")
  try require(agent?.origin == "launchd", agent?.origin ?? "nil")
  guard let agent else { throw SafetyError("Missing test launch agent") }
  // The scan asks launchd in-process. launchctl is the oracle for what launchd would print.
  let oracle = try Native.output("/bin/launchctl", ["list"], timeout: 5).split(separator: "\n")
    .contains { $0.hasPrefix("\(agent.root.pid)\t") && $0.hasSuffix("\t\(label)") }
  try require(
    oracle && (try Native.launchdLabels()[agent.root.pid]) == label,
    "launchd and launchctl name the same job")
  try Controller.stopService(agent)
  loaded = false
  let gone = try Controller.wait(for: agent.members, upTo: 5)
  try require(gone.isEmpty, "unload stops the agent's server")
  let listing = try Native.output("/bin/launchctl", ["list"], timeout: 5)
  try require(!listing.contains(label), "agent is no longer registered")
  // 2. An application bundle whose process listens: Apps lane, merged under the bundle name.
  let app = dir.appendingPathComponent("Bollard Check.app")
  try FileManager.default.createDirectory(
    at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
  try """
  <?xml version="1.0" encoding="UTF-8"?>
  <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
  <plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>check</string>
  <key>CFBundleIdentifier</key><string>\(label).app</string>
  <key>CFBundleName</key><string>Bollard Check</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  </dict></plist>
  """.write(
    to: app.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
  // A real Mach-O inside the bundle, so the listening process is the application itself.
  let source = dir.appendingPathComponent("check.c")
  try """
  #include <netinet/in.h>
  #include <sys/socket.h>
  #include <unistd.h>
  int main(void) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET; a.sin_port = 0; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 4)) return 1;
    alarm(90);
    for (;;) { int c = accept(s, 0, 0); if (c >= 0) close(c); }
  }
  """.write(to: source, atomically: true, encoding: .utf8)
  let executable = app.appendingPathComponent("Contents/MacOS/check")
  _ = try Native.output("/usr/bin/clang", ["-O1", "-o", executable.path, source.path], timeout: 60)
  let appProcess = try fixtures.spawn(executable.path, [])
  var row: Workload?
  for _ in 0..<50 {
    row = try scanner.scan().workloads.first {
      $0.root.pid == appProcess.processIdentifier && $0.root.parent == getpid() && !$0.ports.isEmpty
    }
    if row != nil { break }
    Thread.sleep(forTimeInterval: 0.2)
  }
  try require(
    row?.section == .apps && row?.name == "Bollard Check" && row?.blocked == nil,
    "scripted app is an App row: \(String(describing: row?.section)) \(row?.name ?? "")")
  try require(row?.restartReason != nil, "apps do not restart from Terminal")
  guard case .failure = Controller.stopAll([row!], .kill)[row!.id] else {
    throw SafetyError("Bulk force quit must not target an app.")
  }
  let forced = try Controller.stop(row!, .kill)
  try require(forced.done, "force quit ends the app's tree")
  // 3. Stop three fixture servers in one call. A fourth must survive.
  let js = dir.appendingPathComponent("server.js")
  try "require('http').createServer((q,s)=>s.end('ok')).listen(0,'127.0.0.1');".write(
    to: js, atomically: true, encoding: .utf8)
  let node = try nodeForChecks()
  let servers = try (0..<4).map { _ in try fixtures.spawn(node, ["server.js"]) }
  let pids = Set(servers.map(\.processIdentifier))
  var rows: [Workload] = []
  for _ in 0..<100 {
    rows = try scanner.scan().workloads.filter {
      $0.root.parent == getpid() && pids.contains($0.root.pid) && !$0.ports.isEmpty
    }
    if rows.count == 4 { break }
    Thread.sleep(forTimeInterval: 0.2)
  }
  try require(rows.count == 4, "four fixture servers for stop all, found \(rows.count)")
  let sibling = rows.removeLast()
  try controllerChecks(fixtures, scanner: scanner, servers: rows)
  try require(
    try Native.snapshot()[sibling.root.pid]?.identity == sibling.id, "unselected sibling stopped")
  print(
    "Service checks passed: launch agent unloaded; app force quit; batch stopped three servers, reported a controller survivor and rechecked the orphaned helper"
  )
}

/// The verified controller exits on TERM. Its child deliberately survives and can open a listener.
private func controllerChecks(
  _ fixtures: Fixtures, scanner: BollardCore.Scanner, servers: [Workload]
) throws {
  let dir = fixtures.dir
  let script = dir.appendingPathComponent("control.py")
  let code = """
    import signal, socket, subprocess
    signal.alarm(90)
    subprocess.Popen(['/usr/bin/python3', 'helper.py'], start_new_session=True)
    server = socket.socket()
    server.bind(('127.0.0.1', 0))
    server.listen()
    signal.pause()
    """
  try code.write(to: script, atomically: true, encoding: .utf8)
  try """
  import os, signal, socket, time
  signal.alarm(90)
  def wait_for(name):
      while not os.path.exists(name):
          if not os.path.exists('control.py'): raise SystemExit
          time.sleep(0.02)
  open('started', 'w').close()
  wait_for('listen')
  with socket.socket() as server:
      server.bind(('127.0.0.1', 0))
      server.listen()
      open('ready', 'w').close()
      wait_for('close')
  open('closed', 'w').close()
  signal.pause()
  """.write(to: dir.appendingPathComponent("helper.py"), atomically: true, encoding: .utf8)
  let original = Controllers.file
  defer { Controllers.file = original }
  Controllers.file = dir.appendingPathComponent("controllers.json")
  try """
  {"controllers":[{"directory":"\(dir.path)","script":"control.py","sha256":"\(sha256Text(code))","timeout":1}]}
  """.write(to: Controllers.file, atomically: true, encoding: .utf8)
  let process = try fixtures.spawn("/usr/bin/python3", [script.path, "run"])
  var controller: Workload?
  for _ in 0..<50 {
    // The Python launcher may exec again before the helper script starts.
    guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("started").path) else {
      Thread.sleep(forTimeInterval: 0.1)
      continue
    }
    controller = try scanner.scan().workloads.first {
      $0.root.pid == process.processIdentifier && $0.root.parent == getpid()
        && $0.controller != nil && !$0.ports.isEmpty && $0.members.count == 2
    }
    if controller != nil { break }
    Thread.sleep(forTimeInterval: 0.1)
  }
  guard let controller,
    let child = controller.members.first(where: { $0.parent == controller.root.pid })
  else { throw SafetyError("Missing controller or child fixture.") }
  defer { try? Native.signal(child, SIGKILL) }
  try (code + "\n# edited").write(to: script, atomically: true, encoding: .utf8)
  guard case .failure = Controller.stopAll([controller])[controller.id] else {
    throw SafetyError("Batch accepted an edited controller.")
  }
  try code.write(to: script, atomically: true, encoding: .utf8)
  let results = Controller.stopAll(servers + [controller])
  try require(results.count == servers.count + 1, "one result per workload")
  for server in servers {
    let outcome = try results[server.id]?.get()
    try require(outcome?.done == true, "batch left a server running")
  }
  let outcome = try results[controller.id]?.get()
  try require(outcome?.signalled.map(\.identity) == [controller.id], "only signal the controller")
  try require(outcome?.remaining.map(\.identity) == [child.identity], "report the surviving child")

  // Supply the same prior-agent evidence the scanner records, using only our own orphan.
  guard let orphan = try Native.snapshot()[child.pid], orphan.identity == child.identity,
    orphan.parent == 1,
    var reviewed = Policy.workloads(
      [child.pid: orphan], listeners: [], orphans: [child.identity],
      now: Date().timeIntervalSince1970 + Policy.settleTime
    ).first
  else { throw SafetyError("Missing orphaned fixture.") }
  reviewed.formerAgent = controller.id
  func transition(_ command: String, until marker: String) throws {
    try Data().write(to: dir.appendingPathComponent(command))
    for _ in 0..<100 {
      if FileManager.default.fileExists(atPath: dir.appendingPathComponent(marker).path) { return }
      Thread.sleep(forTimeInterval: 0.05)
    }
    throw SafetyError("Orphan fixture did not acknowledge \(command).")
  }
  var changed = reviewed
  changed.members.append(controller.root)
  guard case .failure = Controller.stopAll([changed])[changed.id] else {
    throw SafetyError("Batch accepted a changed orphan tree.")
  }
  try transition("listen", until: "ready")
  guard case .failure = Controller.stopAll([reviewed])[reviewed.id] else {
    throw SafetyError("Batch stopped a helper that opened a listener after review.")
  }
  try transition("close", until: "closed")
  let cleaned = try Controller.stopAll([reviewed])[reviewed.id]?.get()
  try require(cleaned?.done == true, "unmanaged orphan should exit after its listener closes")
}
