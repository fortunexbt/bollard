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
    var timeout: TimeInterval
    var keep: Bool
  }
  private struct Child {
    var keep: Bool
    var exit: Int32?
  }
  private static let children = Mutex<[pid_t: Child]>([:])
  private static let queue = DispatchQueue(label: "bollard.agent-servers")
  nonisolated(unsafe) private static var signals: [DispatchSourceSignal] = []

  /// Starts the command, then waits until it listens, exits or runs out of time.
  static func start(_ request: Request, scanner: BollardCore.Scanner) throws -> (
    text: String, failed: Bool
  ) {
    var isDirectory: ObjCBool = false
    guard request.directory.hasPrefix("/"),
      FileManager.default.fileExists(atPath: request.directory, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw SafetyError("directory must be the absolute path of an existing folder.") }
    guard let port = Ports.firstFree(from: request.port) else {
      throw SafetyError("No free port from \(request.port).")
    }
    let log = try logFile()
    let began = Date()
    let pid = try spawn(request, port: port, log: log)
    let deadline = began.addingTimeInterval(request.timeout)
    var firstListener: Date?
    repeat {
      if let site = try listening(pid, scanner), site.ports.contains(port) || site.page != nil {
        let seen = firstListener ?? Date()
        firstListener = seen
        // Some tools open a helper port first. Give the requested one a moment to follow.
        if site.ports.contains(port) || Date().timeIntervalSince(seen) > 2 {
          let bound = site.ports.contains(port) ? port : site.page!
          return (ready(bound, port, request, pid, log, Date().timeIntervalSince(began)), false)
        }
      } else if let status = children.withLock({ $0[pid]?.exit }), !alive(pid) {
        children.withLock { $0[pid] = nil }
        return ("The command exited (\(reason(status))) without listening.\n\(tail(log))", true)
      }
      Thread.sleep(forTimeInterval: 0.2)
    } while Date() < deadline
    return (
      "Still running after \(Int(request.timeout))s but not listening yet. PID \(pid), log \(log.path)\nUse wait_for_port, or stop_server with pid:\(pid).\n\(tail(log))",
      true
    )
  }

  private static func ready(
    _ bound: Int, _ port: Int, _ request: Request, _ pid: pid_t, _ log: URL, _ took: TimeInterval
  ) -> String {
    var lines = [
      "Listening at http://localhost:\(bound) after \(String(format: "%.1f", took))s. PID \(pid), log \(log.path)"
    ]
    if port != request.port { lines.append("Port \(request.port) was taken, so PORT was \(port).") }
    if bound != port { lines.append("The command chose its own port and ignored PORT=\(port).") }
    lines.append(
      request.keep
        ? "It keeps running after this session. Stop it with stop_server :\(bound)."
        : "It stops when this session ends, or with stop_server :\(bound).")
    return lines.joined(separator: "\n")
  }

  /// TCP ports held by the process group or its job, and the port that serves pages.
  private static func listening(_ pid: pid_t, _ scanner: BollardCore.Scanner) throws -> (
    ports: Set<Int>, page: Int?
  )? {
    let scan = try scanner.scan(apps: openApplications())
    let held = scan.listeners.filter { $0.transport == .tcp && getpgid($0.pid) == pid }
    guard !held.isEmpty else { return nil }
    let owners = Set(held.map(\.pid))
    let page = scan.workloads.first { w in
      w.section != .agents && w.listeners.contains { owners.contains($0.pid) }
    }?.url?.port
    return (Set(held.map(\.port)), page)
  }

  private static func spawn(_ request: Request, port: Int, log: URL) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_APPEND, 0)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)
    posix_spawn_file_actions_addchdir(&actions, request.directory)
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
    var environment = ProcessInfo.processInfo.environment
    environment["PORT"] = String(port)
    let arguments = ["/bin/zsh", "-lc", request.command]
    var argv = arguments.map { strdup($0) } + [nil]
    var envp = environment.map { strdup("\($0)=\($1)") } + [nil]
    defer { for pointer in argv + envp { free(pointer) } }
    stopWithSession()
    var pid: pid_t = 0
    let status = posix_spawn(&pid, arguments[0], &actions, &attributes, &argv, &envp)
    guard status == 0 else {
      throw SafetyError("Could not start the command: \(String(cString: strerror(status))).")
    }
    children.withLock { $0[pid] = Child(keep: request.keep) }
    let child = pid
    Thread.detachNewThread {
      var status: Int32 = 0
      while waitpid(child, &status, 0) == -1, errno == EINTR {}
      children.withLock { $0[child]?.exit = status }
    }
    return pid
  }

  private static func alive(_ group: pid_t) -> Bool { kill(-group, 0) == 0 }

  /// Agents close an MCP server by ending its input or with a signal, often moments before SIGKILL.
  private static func stopWithSession() {
    guard signals.isEmpty else { return }
    for number in [SIGINT, SIGTERM, SIGHUP] {
      signal(number, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
      source.setEventHandler {
        stopAll()
        exit(0)
      }
      source.resume()
      signals.append(source)
    }
  }

  /// Asks every group to exit now. A detached shell force quits what is left after three seconds,
  /// because this process may not live that long.
  static func stopAll() {
    let groups = children.withLock { all in
      defer { all = [:] }
      return all.filter { !$0.value.keep && alive($0.key) }.keys.map { "-\($0)" }
    }
    guard !groups.isEmpty else { return }
    for group in groups { kill(pid_t(group)!, SIGTERM) }
    let reaper = Process()
    reaper.executableURL = URL(fileURLWithPath: "/bin/sh")
    reaper.arguments =
      [
        "-c", "trap '' INT TERM HUP; sleep 3; kill -KILL -- \"$@\" 2>/dev/null", "sh",
      ] + groups
    reaper.standardInput = FileHandle.nullDevice
    reaper.standardOutput = FileHandle.nullDevice
    reaper.standardError = FileHandle.nullDevice
    try? reaper.run()
  }

  private static func logFile() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bollard-servers")
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let log = folder.appendingPathComponent("\(UUID().uuidString.prefix(8)).log")
    guard
      FileManager.default.createFile(
        atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else { throw SafetyError("Could not create a log in \(folder.path).") }
    return log
  }

  private static func tail(_ log: URL) -> String {
    guard let handle = try? FileHandle(forReadingFrom: log) else { return "No output." }
    defer { try? handle.close() }
    let end = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: end > 4000 ? end - 4000 : 0)
    let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty
      ? "No output." : text.split(separator: "\n").suffix(30).joined(separator: "\n")
  }

  private static func reason(_ status: Int32) -> String {
    let signal = status & 0x7f
    return signal == 0 ? "status \((status >> 8) & 0xff)" : "signal \(signal)"
  }
}
