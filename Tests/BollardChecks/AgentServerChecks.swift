import BollardCore
import Darwin
import Foundation

/// One agent session: `Bollard --mcp` on pipes that stay open until the agent goes away.
private final class Session {
  let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private var buffer = Data()
  private var next = 0

  init() throws {
    process.executableURL = Bundle.main.executableURL!.deletingLastPathComponent()
      .appendingPathComponent("Bollard")
    process.arguments = ["--mcp"]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
  }
  func send(_ tool: String, _ arguments: [String: Any]) throws {
    next += 1
    let request = try JSONSerialization.data(withJSONObject: [
      "jsonrpc": "2.0", "id": next, "method": "tools/call",
      "params": ["name": tool, "arguments": arguments],
    ])
    try input.fileHandleForWriting.write(contentsOf: request + Data("\n".utf8))
  }
  func receive() throws -> (text: String, failed: Bool) {
    while true {
      if let end = buffer.firstIndex(of: 10) {
        let line = buffer[..<end]
        buffer = Data(buffer[buffer.index(after: end)...])
        let reply = try JSONSerialization.jsonObject(with: line) as? [String: Any]
        let result = reply?["result"] as? [String: Any]
        let content = result?["content"] as? [[String: Any]]
        return (content?.first?["text"] as? String ?? "", result?["isError"] as? Bool ?? true)
      }
      let more = output.fileHandleForReading.availableData
      guard !more.isEmpty else { return ("Bollard is gone.", true) }
      buffer += more
    }
  }
  func call(_ tool: String, _ arguments: [String: Any]) throws -> (text: String, failed: Bool) {
    try send(tool, arguments)
    return try receive()
  }
  /// Ends the session the way a client does, or by closing both pipes at once as a crash would.
  func end(crash: Bool = false, signal: Int32? = nil) {
    if crash { try? output.fileHandleForReading.close() }
    try? input.fileHandleForWriting.close()
    if let signal { kill(process.processIdentifier, signal) }
  }
  func exits(within seconds: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    return !process.isRunning
  }
}

/// Starts real servers the way agents do, then ends their sessions in every way we have seen.
/// Every result is reported, so one run against an older build shows each check that it fails.
func agentServerChecks() throws {
  signal(SIGPIPE, SIG_IGN)
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
    "bollard server check \(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let script = folder.appendingPathComponent("serve.py")
  try """
  import http.server, os, signal, subprocess, sys, threading, time
  mode, port = sys.argv[1], int(os.environ["PORT"])
  def serve(port):
      http.server.ThreadingHTTPServer(("127.0.0.1", port), http.server.SimpleHTTPRequestHandler).serve_forever()
  if mode == "stubborn":
      signal.signal(signal.SIGTERM, signal.SIG_IGN)
  if mode == "daemon":
      if os.fork(): os._exit(0)
      os.setsid()
      if os.fork(): os._exit(0)
  if mode == "child":
      subprocess.Popen([sys.executable, __file__, "plain"], start_new_session=True).wait()
  if mode == "helper":
      threading.Thread(target=serve, args=(port + 40,), daemon=True).start()
      time.sleep(4)
  if mode == "tls":
      import ssl
      server = http.server.HTTPServer(("127.0.0.1", port), http.server.SimpleHTTPRequestHandler)
      context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
      context.load_cert_chain("cert.pem", "key.pem")
      server.socket = context.wrap_socket(server.socket, server_side=True)
      server.serve_forever()
  if mode == "spam":
      threading.Thread(target=serve, args=(port,), daemon=True).start()
      for _ in range(20): print("x" * 1000000, flush=True)
      time.sleep(300)
  serve(port)

  """.write(to: script, atomically: true, encoding: .utf8)

  var failures: [String] = []
  func check(_ passed: Bool, _ name: String, _ detail: String = "") {
    print(passed ? "  ok    \(name)" : "  FAIL  \(name) \(detail.prefix(400))")
    if !passed { failures.append(name) }
  }
  var from = 42100
  func port() throws -> Int {
    guard let port = Ports.firstFree(from: from) else { throw SafetyError("No free port.") }
    from = port + 50
    return port
  }
  func options(_ mode: String, _ port: Int, _ more: [String: Any] = [:]) -> [String: Any] {
    ["command": "exec python3 serve.py \(mode)", "directory": folder.path, "port": port].merging(
      more
    ) { $1 }
  }
  func pid(_ text: String) -> Int32 {
    text.firstMatch(of: /PID (\d+)/).flatMap { Int32($0.1) } ?? 0
  }
  func log(_ text: String) -> String {
    text.firstMatch(of: /log (\S+)/).map { String($0.1) } ?? ""
  }
  func freed(_ port: Int, _ seconds: TimeInterval = 10) -> Bool {
    Ports.wait(for: port, listening: false, timeout: seconds)
  }
  /// Nothing a failed check leaves behind may outlive the run.
  var used: [Int] = []
  defer {
    for port in used where !Ports.isFree(port) {
      let held = (try? Native.sockets())?.filter { $0.port == port && $0.transport == .tcp } ?? []
      for holder in Set(held.map(\.pid)) { kill(holder, SIGKILL) }
    }
  }
  func fresh() throws -> Int {
    let port = try port()
    used += [port, port + 40]
    return port
  }

  let spam = try Session()
  let spamPort = try fresh()
  let spamming = try spam.call("start_server", options("spam", spamPort))

  // The basics.
  let first = try fresh()
  let fixed = try fresh()
  let main = try Session()
  let started = try main.call("start_server", options("plain", first))
  check(
    !started.failed && started.text.contains("http://localhost:\(first) "),
    "starts on the preferred port", started.text)
  check(started.text.contains("GET / returned 200"), "reports the HTTP status", started.text)
  let missing = try main.call("start_server", options("plain", first, ["path": "/missing"]))
  used.append(first + 1)
  check(missing.text.contains("Port \(first) was taken"), "moves past a busy port", missing.text)
  check(
    missing.text.contains("GET /missing returned 404"), "checks the path it was given", missing.text
  )
  let own = try main.call(
    "start_server",
    options("", first, ["command": "python3 -m http.server \(fixed) --bind 127.0.0.1"]))
  check(
    !own.failed && own.text.contains("http://localhost:\(fixed) "),
    "reports the port the command really used", own.text)
  let owner = try main.call("port_owner", ["port": first])
  check(owner.text.contains("pid ") && !owner.text.contains("\n"), "one line per owner", owner.text)
  let list = try main.call("list_servers", [:])
  check(
    list.text.contains(":\(first) ") && !list.text.hasPrefix("["), "the list is short lines",
    list.text)
  let broken = try main.call(
    "start_server", options("", first, ["command": "echo broken >&2; exit 3"]))
  check(
    broken.failed && broken.text.contains("status 3") && broken.text.contains("broken"),
    "a failed start returns its log", broken.text)
  check(
    try main.call("start_server", options("plain", first, ["directory": "relative"])).failed,
    "a relative folder is refused")
  let badPort = try main.call("start_server", options("plain", 70000))
  let badTime = try main.call("start_server", options("plain", first, ["timeout_seconds": -1]))
  check(
    badPort.text.hasPrefix("port must") && badTime.text.hasPrefix("timeout_seconds must"),
    "a bad port or timeout is named", badPort.text)

  // Restarting.
  let again = try main.call("start_server", options("plain", first, ["replace": true]))
  check(
    !again.failed && again.text.contains("http://localhost:\(first) ")
      && pid(again.text) != pid(started.text), "replace restarts on the same port", again.text)

  // Every PID it returns can be stopped.
  let slow = try main.call(
    "start_server", options("", first, ["command": "exec sleep 60", "timeout_seconds": 1]))
  check(
    try !main.call("stop_server", ["target": "pid:\(pid(slow.text))"]).failed,
    "stops by the PID of a start that timed out", slow.text)
  let background = try fresh()
  let left = try main.call(
    "start_server", options("", background, ["command": "python3 serve.py plain &"]))
  // The shell has exited. While its group lives, the kernel must not give its PID to anyone else.
  let group = getpgid(pid(left.text))
  let leader = try Native.table().first { $0.pid == group }
  check(
    leader?.status == 5, "keeps the PID of a leader that exited",
    left.text)
  check(
    try !main.call("stop_server", ["target": "pid:\(pid(left.text))"]).failed && freed(background),
    "stops by PID after cmd &", left.text)

  // Tools that open other ports, or leave the process group.
  let helper = try fresh()
  let page = try main.call("start_server", options("helper", helper))
  check(
    page.text.contains("http://localhost:\(helper) "), "does not settle for a helper port",
    page.text)
  _ = try Native.output(
    "/usr/bin/openssl",
    [
      "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost", "-days", "2",
      "-keyout", folder.path + "/key.pem", "-out", folder.path + "/cert.pem",
    ], timeout: 30)
  let tls = try fresh()
  let secure = try main.call("start_server", options("tls", tls))
  check(
    secure.text.contains("https://localhost:\(tls) ") && secure.text.contains("returned 200"),
    "returns an https address for an https server", secure.text)
  let daemon = try fresh()
  let detached = try main.call("start_server", options("daemon", daemon, ["timeout_seconds": 10]))
  check(
    !detached.failed && detached.text.contains(":\(daemon) "), "follows a server that detaches",
    detached.text)
  let child = try fresh()
  let split = try main.call("start_server", options("child", child, ["timeout_seconds": 10]))
  check(!split.failed, "follows a child in a session of its own", split.text)

  // Another session sees the project and stops only the server.
  let shared = try fresh()
  _ = try main.call("start_server", options("plain", shared))
  let other = try Session()
  let seen = try other.call("port_owner", ["port": shared])
  check(
    seen.text.contains(folder.lastPathComponent), "another session names the project", seen.text)
  let refused = try other.call("stop_server", ["target": ":\(shared)"])
  check(
    !refused.failed && freed(shared) && main.process.isRunning,
    "another session stops the server, not its Bollard", refused.text)
  other.end()

  // Waiting costs next to nothing.
  let before = Native.usage(main.process.processIdentifier)?.cpu ?? 0
  _ = try main.call(
    "start_server", options("", first, ["command": "exec sleep 60", "timeout_seconds": 6]))
  let cost = Double((Native.usage(main.process.processIdentifier)?.cpu ?? 0) - before) / 6e9 * 100
  check(cost < 3, "waits on under 3% of a core", String(format: "%.1f%%", cost))
  print(String(format: "        %.1f%% of a core while waiting", cost))

  let kept = try fresh()
  let keep = try main.call("start_server", options("plain", kept, ["keep_running": true]))
  let output = log(again.text)
  check(FileManager.default.fileExists(atPath: output), "a running server has a log", output)
  main.end()
  check(main.exits(within: 5), "the session ends")
  check(
    [first, first + 1, fixed, daemon, child, helper].allSatisfy { freed($0) },
    "servers stop when the session ends, detached or not",
    "still up: \([first, first + 1, fixed, daemon, child, helper].filter { !Ports.isFree($0) })")
  check(!FileManager.default.fileExists(atPath: output), "and their logs go with them")
  check(!keep.failed && Ports.isListening(kept), "a kept server outlives the session", keep.text)
  let later = try Session()
  let stopped = try later.call("stop_server", ["target": ":\(kept)"])
  check(!stopped.failed && freed(kept), "and still stops by port", stopped.text)

  // The agent's secrets stay out of the answer, even when only the shell shows what they are.
  let exposed = try fresh()
  let secret = Process()
  secret.executableURL = URL(fileURLWithPath: "/bin/zsh")
  secret.arguments = [
    "-c", "python3 -m http.server \(exposed) --bind 127.0.0.1 --directory \"$VALUE\"; true",
  ]
  let hidden = folder.appendingPathComponent("sk-live-FAKE0123")
  try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
  secret.environment = ProcessInfo.processInfo.environment.merging(["VALUE": hidden.path]) { $1 }
  secret.currentDirectoryURL = folder
  try secret.run()
  check(Ports.wait(for: exposed, listening: true, timeout: 20), "secret fixture")
  let shown = try later.call("port_owner", ["port": exposed])
  check(
    shown.text.contains("pid ") && !shown.text.contains("FAKE0123"),
    "port_owner hides arguments of an inline script", shown.text)
  _ = try later.call("stop_server", ["target": ":\(exposed)"])
  later.end()

  // A client that crashes in the middle of a call.
  let crashed = try fresh()
  let gone = try Session()
  _ = try gone.call("start_server", options("plain", crashed))
  try gone.send("list_servers", [:])
  gone.end(crash: true)
  check(freed(crashed), "servers stop when the agent dies during a call")

  let waiting = try Session()
  try waiting.send(
    "start_server", options("", first, ["command": "exec sleep 60", "timeout_seconds": 40]))
  Thread.sleep(forTimeInterval: 1)
  waiting.end()
  check(waiting.exits(within: 6), "a start notices the end of the session")
  if waiting.process.isRunning { waiting.process.terminate() }

  // Input that ends just as a signal arrives, with servers that ignore SIGTERM.
  var ending: [(Session, Int)] = []
  for _ in 0..<8 {
    let port = try fresh()
    let session = try Session()
    try session.send("start_server", options("stubborn", port))
    ending.append((session, port))
  }
  for (session, _) in ending { _ = try session.receive() }
  for (session, _) in ending { session.end(signal: SIGTERM) }
  Thread.sleep(forTimeInterval: 3)
  let survivors = ending.filter { !freed($0.1, 5) }.count
  check(survivors == 0, "stubborn servers never survive", "\(survivors) of 8 did")

  // Two agents that want the same port at the same moment.
  var lost = 0
  for _ in 0..<5 {
    let port = try fresh()
    used.append(port + 1)
    let pair = [try Session(), try Session()]
    for session in pair { try session.send("start_server", options("plain", port)) }
    for session in pair where try session.receive().failed { lost += 1 }
    for session in pair { session.end() }
  }
  check(lost == 0, "two sessions can want one port", "\(lost) of 10 starts failed")

  let limit = Date().addingTimeInterval(20)
  func size() -> Int {
    (try? FileManager.default.attributesOfItem(atPath: log(spamming.text))[.size] as? Int) ?? 0
  }
  while size() > 1 << 20 || size() == 0, Date() < limit { Thread.sleep(forTimeInterval: 0.5) }
  check((1..<(1 << 20)).contains(size()), "a log cannot fill the disk", "\(size()) bytes")
  spam.end()

  guard failures.isEmpty else {
    throw SafetyError(
      "\(failures.count) agent server checks failed: \(failures.joined(separator: "; "))")
  }
  print("Agent server checks passed")
}
