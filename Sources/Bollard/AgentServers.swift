import BollardCore
import Darwin
import Foundation
import Synchronization

/// Servers started for an agent with `start_server`. Each leads its own process group. They stop
/// when the MCP server does, so a closed session leaves nothing behind unless asked to.
enum AgentServers {
  struct Request {
    var command: String
    var directory: String
    var port: Int
    var path: String?
    var timeout: TimeInterval
    var keep: Bool
    var replace: Bool
  }
  private struct Child {
    var job: StartedJob
    var request: Request
    var log: URL
  }
  private struct State {
    var children: [pid_t: Child] = [:]
    var closing = false
  }
  /// Held while a server starts and while all of them stop, so neither can miss the other.
  private static let state = Mutex(State())
  private static let queue = DispatchQueue(label: "bollard.agent-servers")
  nonisolated(unsafe) private static var sources: [any DispatchSourceProtocol] = []
  /// A server that logs without end must not fill the disk.
  private static let logLimit = 8 << 20

  /// Starts the command, then waits until it answers, exits or runs out of time.
  static func start(_ request: Request, scanner: BollardCore.Scanner, abandoned: () -> Bool) throws
    -> (text: String, failed: Bool)
  {
    var isDirectory: ObjCBool = false
    guard request.directory.hasPrefix("/"),
      FileManager.default.fileExists(atPath: request.directory, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw SafetyError("directory must be the absolute path of an existing folder.") }
    let replaced = request.replace ? try replace(request) : []
    let folder = try logFolder()
    let (port, reservation) = try reserve(from: request.port, in: folder)
    defer { close(reservation) }
    let began = Date()
    let pid = try spawn(request, port: port, in: folder)
    let log = state.withLock { $0.children[pid]!.log }
    let deadline = began.addingTimeInterval(request.timeout)
    var notes = replaced.map { "Replaced the server that had it (PID \($0))." }
    if port != request.port { notes.append("Port \(request.port) was taken, so PORT was \(port).") }

    var bound: Int?
    var nextLook = began.addingTimeInterval(2)
    var emptySince: Date?
    var known: (ports: Set<Int>, since: Date) = ([], began)
    var hit = false
    while bound == nil {
      if abandoned() { return ("The session ended.", true) }
      // Asking for the whole process table is the costly part, so it waits for a sign of change.
      let answers = Ports.isListening(port)
      if (answers && !hit) || Date() >= nextLook || exited(pid) {
        nextLook = Date().addingTimeInterval(emptySince == nil ? 2 : 0.3)
        hit = answers
        let look = try adopt(pid)
        if look.members.isEmpty, look.exited {
          let since = emptySince ?? Date()
          emptySince = since
          nextLook = Date().addingTimeInterval(0.3)
          // A daemon can be between two forks. Give it a moment to show up.
          if Date().timeIntervalSince(since) > 1 {
            return finish(pid, port: port, listening: answers, notes)
          }
        } else {
          emptySince = nil
        }
        let ports = Set(look.listeners.map(\.port))
        if ports != known.ports { known = (ports, Date()) }
        if ports.contains(port) {
          bound = port
        } else if !ports.isEmpty {
          nextLook = min(nextLook, Date().addingTimeInterval(0.5))
          bound = try page(
            ports, look, log, settled: Date().timeIntervalSince(known.since) > 3, scanner)
        }
      }
      if bound != nil { break }
      if Date() >= deadline {
        let root = try adopt(pid).root ?? pid
        notes.append(
          "Still running after \(Int(request.timeout))s but not listening yet. PID \(root), log \(log.path)"
        )
        notes.append("Use wait_for_port, or stop_server with pid:\(root).")
        notes.append(tail(log))
        return (notes.joined(separator: "\n"), true)
      }
      Thread.sleep(forTimeInterval: exited(pid) ? 0.3 : 0.1)
    }
    return try answer(
      pid, bound!, port, request, log, notes, began: began, deadline: deadline,
      abandoned: abandoned)
  }

  /// The port that serves pages when the command ignored PORT. Tools often open a debugger or
  /// helper port first, so prefer the address in the log and otherwise wait for the ports to settle.
  private static func page(
    _ ports: Set<Int>, _ look: StartedJob.Snapshot, _ log: URL, settled: Bool,
    _ scanner: BollardCore.Scanner
  ) throws -> Int? {
    let text = tail(log).replacing(/\u{1B}\[[0-9;]*m/, with: "")
    let named = text.matches(
      of: /https?:\/\/(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):(\d+)/
    ).compactMap { Int($0.1) }
    if let port = named.first(where: ports.contains) { return port }
    guard settled else { return nil }
    let members = Set(look.members.map(\.pid))
    let scan = try scanner.scan(apps: openApplications())
    let guess = scan.workloads.first { $0.listeners.contains { members.contains($0.pid) } }?.url?
      .port
    return guess.flatMap { ports.contains($0) ? $0 : nil } ?? ports.min()
  }

  /// Asks for the page, because a port can open long before the server can answer.
  private static func answer(
    _ pid: pid_t, _ bound: Int, _ port: Int, _ request: Request, _ log: URL, _ notes: [String],
    began: Date, deadline: Date, abandoned: () -> Bool
  ) throws -> (text: String, failed: Bool) {
    let listening = Date().timeIntervalSince(began)
    let host = try host(for: bound, of: pid)
    let path = request.path ?? "/"
    let limit = max(
      request.path == nil ? min(deadline, Date().addingTimeInterval(15)) : deadline,
      Date().addingTimeInterval(2))
    var scheme = "http"
    var status: String?
    while status == nil, Date() < limit {
      if abandoned() { return ("The session ended.", true) }
      let look = try adopt(pid)
      if look.members.isEmpty, look.exited {
        return finish(pid, port: port, listening: false, notes)
      }
      for candidate in ["http", "https"] {
        let left = limit.timeIntervalSinceNow
        guard left > 0.2,
          let code = fetch("\(candidate)://\(host):\(bound)\(path)", within: left)
        else { continue }
        // A TLS server can answer plain HTTP with a complaint. Its real answer is over https.
        if candidate == "http" || status == nil || !code.hasPrefix("400") {
          if candidate == "https" { scheme = candidate }
          status = code
        }
        if !code.hasPrefix("400") { break }
      }
      if status == nil { Thread.sleep(forTimeInterval: 0.3) }
    }
    let look = try adopt(pid)
    let root = look.root ?? pid
    let several = Set(look.listeners.map(\.port)).count > 1
    let target = several ? "pid:\(root)" : ":\(bound)"
    var lines = [
      "Listening at \(scheme)://\(host):\(bound) after \(String(format: "%.1f", listening))s. PID \(root), log \(log.path)"
    ]
    lines.append(
      status.map { "GET \(path) returned \($0)." }
        ?? "No HTTP response to GET \(path) within \(Int(limit.timeIntervalSince(began) - listening))s."
    )
    lines += notes
    if bound != port { lines.append("The command chose its own port and ignored PORT=\(port).") }
    lines.append(
      request.keep
        ? "It keeps running after this session. Stop it with stop_server \(target)."
        : "It stops when this session ends, or with stop_server \(target).")
    return (lines.joined(separator: "\n"), status == nil && request.path != nil)
  }

  /// `localhost`, unless the server is only on another address or shares its port with someone.
  private static func host(for port: Int, of pid: pid_t) throws -> String {
    guard let look = try? adopt(pid),
      let listener = look.listeners.first(where: { $0.port == port })
    else { return "localhost" }
    let members = Set(look.members.map(\.pid))
    let shared = try Native.sockets().contains {
      $0.port == port && $0.transport == .tcp && !members.contains($0.pid)
    }
    let loopback = ["127.0.0.1", "::1"].contains(listener.address)
    if listener.wildcard || (loopback && !shared) { return "localhost" }
    return listener.address.contains(":") ? "[\(listener.address)]" : listener.address
  }

  /// The status of one request, plus where it redirects. curl keeps the app's transport security
  /// and proxy settings out of a request to this Mac.
  private static func fetch(_ url: String, within seconds: TimeInterval) -> String? {
    let output = try? Native.output(
      "/usr/bin/curl",
      [
        "-qgsk", "--noproxy", "*", "--max-time", String(format: "%.1f", seconds), "-o",
        "/dev/null", "-w", "%{http_code} %{redirect_url}", "--url", url,
      ], timeout: seconds + 1)
    guard let output, let code = Int(output.prefix(3)), code >= 100 else { return nil }
    let redirect = output.dropFirst(4)
    return redirect.isEmpty ? "\(code)" : "\(code) to \(redirect)"
  }

  /// Forgets a command that ended and says how.
  private static func finish(_ pid: pid_t, port: Int, listening: Bool, _ notes: [String]) -> (
    text: String, failed: Bool
  ) {
    let child = state.withLock { $0.children.removeValue(forKey: pid) }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1, errno == EINTR {}
    let output = child.map { tail($0.log) } ?? ""
    if let log = child?.log { try? FileManager.default.removeItem(at: log) }
    if status == 0, listening {
      return (
        "The command exited, and something it does not own now listens on port \(port). Bollard will not stop it with this session.\n\(output)",
        false
      )
    }
    return (
      (notes + ["The command exited (\(reason(status))) without listening.", output])
        .joined(separator: "\n"), true
    )
  }

  // MARK: Stopping

  /// Stops a server this session started, or returns nil when the target is something else.
  static func stop(_ target: String, _ signal: Signal) throws -> (text: String, failed: Bool)? {
    let parts = target.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, let number = Int(parts[1]), ["", "port", "pid"].contains(parts[0])
    else { return nil }
    let found = state.withLock { $0.children }.values.first { child in
      parts[0] == "pid" ? child.job.leads(Int32(clamping: number)) : holds(child, number)
    }
    guard let child = found, let look = try? child.job.snapshot(), !look.members.isEmpty else {
      return nil
    }
    let root = look.root ?? child.job.root
    let name = URL(fileURLWithPath: child.request.directory).lastPathComponent
    let result = try child.job.stop(signal)
    guard result.left.isEmpty else {
      let left = result.left.map(String.init).joined(separator: " ")
      return (
        "\(signal.rawValue): \(name) still running: \(left). Use signal kill to force quit.", true
      )
    }
    forget(child)
    let n = result.signalled
    return (
      "\(signal.rawValue): \(name) (PID \(root)) exited · \(n) process\(n == 1 ? "" : "es")", false
    )
  }

  private static func holds(_ child: Child, _ port: Int) -> Bool {
    (try? child.job.snapshot())?.listeners.contains { $0.port == port } ?? false
  }

  /// Stops this session's own server on the port, or an earlier run of the same command there.
  private static func replace(_ request: Request) throws -> [Int32] {
    var stopped: [Int32] = []
    for child in state.withLock({ $0.children }).values {
      let look = try child.job.snapshot()
      let same =
        child.request.port == request.port && child.request.command == request.command
        && child.request.directory == request.directory
      guard !look.members.isEmpty, same || holds(child, request.port) else { continue }
      if try !child.job.stop(.terminate).left.isEmpty {
        let left = try child.job.stop(.kill).left
        guard left.isEmpty else {
          throw SafetyError(
            "The old server is still running: \(left.map(String.init).joined(separator: " ")).")
        }
      }
      forget(child)
      stopped.append(look.root ?? child.job.root)
    }
    if !stopped.isEmpty { _ = Ports.wait(for: request.port, listening: false, timeout: 2) }
    return stopped
  }

  /// Only now may the kernel use the PID again.
  private static func forget(_ child: Child) {
    state.withLock { $0.children[child.job.root] = nil }
    var status: Int32 = 0
    waitpid(child.job.root, &status, WNOHANG)
    try? FileManager.default.removeItem(at: child.log)
  }

  /// Asks every server to exit now. A detached shell force quits what is left after three seconds,
  /// because this process may not live that long.
  static func stopAll() {
    state.withLock { state in
      state.closing = true
      let children = state.children.values.filter { !$0.request.keep }
      state.children = [:]
      guard !children.isEmpty else { return }
      var targets: [pid_t] = []
      for var child in children {
        let look = (try? child.job.adopt()) ?? (try? child.job.snapshot())
        let members = look?.members ?? []
        // The leader is not reaped yet, so a group with that number is still this one.
        if look == nil || members.contains(where: { $0.pgid == child.job.root }) {
          targets.append(-child.job.root)
        }
        targets += members.filter { $0.pgid != child.job.root }.map(\.pid)
        try? FileManager.default.removeItem(at: child.log)
      }
      guard !targets.isEmpty else { return }
      for target in targets { kill(target, SIGTERM) }
      _ = try? launch(
        [
          "/bin/sh", "-c", "trap '' INT TERM HUP; sleep 3; kill -KILL -- \"$@\"", "sh",
        ] + targets.map(String.init), in: "/", environment: [:], output: "/dev/null")
    }
  }

  /// Agents close an MCP server by ending its input or with a signal, often moments before SIGKILL.
  private static func watch(_ folder: URL) {
    guard sources.isEmpty else { return }
    for number in [SIGINT, SIGTERM, SIGHUP] {
      signal(number, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
      source.setEventHandler {
        stopAll()
        exit(0)
      }
      source.resume()
      sources.append(source)
    }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(5))
    timer.setEventHandler {
      for child in state.withLock({ $0.children }).values { trim(child.log) }
    }
    timer.resume()
    sources.append(timer)
    sweep(folder)
  }

  // MARK: Processes

  private static func exited(_ pid: pid_t) -> Bool { Native.generation(pid) == 0 }

  private static func adopt(_ pid: pid_t) throws -> StartedJob.Snapshot {
    try state.withLock { state in
      guard state.children[pid] != nil else { throw SafetyError("The session ended.") }
      return try state.children[pid]!.job.adopt()
    }
  }

  private static func spawn(_ request: Request, port: Int, in folder: URL) throws -> pid_t {
    watch(folder)
    let log = folder.appendingPathComponent("\(UUID().uuidString.prefix(8)).log")
    let tag = UUID().uuidString
    var environment = ProcessInfo.processInfo.environment
    environment["PORT"] = String(port)
    environment[StartedJob.variable] = tag
    return try state.withLock { state in
      guard !state.closing else { throw SafetyError("The session ended.") }
      let began = Date()
      let pid = try launch(
        ["/bin/zsh", "-lc", request.command], in: request.directory, environment: environment,
        output: log.path)
      state.children[pid] = Child(
        job: StartedJob(root: pid, tag: tag, began: began), request: request, log: log)
      return pid
    }
  }

  /// Runs a program in its own process group. A signal to the agent's group never reaches it.
  private static func launch(
    _ arguments: [String], in directory: String, environment: [String: String], output: String
  ) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }
    // The lock lasts as long as anyone has the log open, which tells a later session to keep it.
    let log = open(output, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
    guard log >= 0 else { throw SafetyError("Could not open \(output).") }
    defer { close(log) }
    flock(log, LOCK_SH | LOCK_NB)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&actions, log, 1)
    posix_spawn_file_actions_adddup2(&actions, log, 2)
    posix_spawn_file_actions_addchdir(&actions, directory)
    var defaults = sigset_t()
    var mask = sigset_t()
    sigfillset(&defaults)
    sigemptyset(&mask)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setsigmask(&attributes, &mask)
    posix_spawnattr_setpgroup(&attributes, 0)
    // The JSON-RPC pipes must not leak into the server.
    posix_spawnattr_setflags(
      &attributes,
      Int16(
        POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
          | POSIX_SPAWN_CLOEXEC_DEFAULT))
    var argv = arguments.map { strdup($0) } + [nil]
    var envp = environment.map { strdup("\($0)=\($1)") } + [nil]
    defer { for pointer in argv + envp { free(pointer) } }
    var pid: pid_t = 0
    let status = posix_spawn(&pid, arguments[0], &actions, &attributes, &argv, &envp)
    guard status == 0 else {
      throw SafetyError("Could not start the command: \(String(cString: strerror(status))).")
    }
    return pid
  }

  /// A free port no other session is about to use. The lock is held until the server listens.
  private static func reserve(from start: Int, in folder: URL) throws -> (port: Int, lock: Int32) {
    var next = start
    while let port = Ports.firstFree(from: next) {
      let path = folder.appendingPathComponent("port-\(port).lock").path
      let lock = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
      guard lock >= 0 else { throw SafetyError("Could not reserve port \(port).") }
      if flock(lock, LOCK_EX | LOCK_NB) == 0, Ports.isFree(port) { return (port, lock) }
      close(lock)
      next = port + 1
    }
    throw SafetyError("No free port from \(start).")
  }

  // MARK: Logs

  private static func logFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bollard-servers")
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return folder
  }

  /// Deletes day-old logs that no server has open.
  private static func sweep(_ folder: URL) {
    let files = try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
    for file in files ?? [] where file.pathExtension == "log" {
      let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
      guard let changed, changed.timeIntervalSinceNow < -86400 else { continue }
      let descriptor = open(file.path, O_RDONLY | O_CLOEXEC)
      guard descriptor >= 0 else { continue }
      if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
        try? FileManager.default.removeItem(at: file)
      }
      close(descriptor)
    }
  }

  /// Keeps the end of a log that outgrew the limit. The server appends, so it carries on after it.
  private static func trim(_ log: URL) {
    guard let handle = try? FileHandle(forUpdating: log) else { return }
    defer { try? handle.close() }
    guard let end = try? handle.seekToEnd(), end > logLimit else { return }
    try? handle.seek(toOffset: end - 65536)
    let kept = (try? handle.read(upToCount: 65536)) ?? Data()
    try? handle.truncate(atOffset: 0)
    try? handle.write(contentsOf: kept)
  }

  private static func tail(_ log: URL) -> String {
    guard let handle = try? FileHandle(forReadingFrom: log) else { return "No output." }
    defer { try? handle.close() }
    let end = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: end > 4000 ? end - 4000 : 0)
    let text = String(decoding: (try? handle.read(upToCount: 4000)) ?? Data(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty
      ? "No output." : text.split(separator: "\n").suffix(30).joined(separator: "\n")
  }

  private static func reason(_ status: Int32) -> String {
    let signal = status & 0x7f
    return signal == 0 ? "status \((status >> 8) & 0xff)" : "signal \(signal)"
  }
}
