import BollardCore
import Foundation
import Synchronization

/// Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0), so coding agents
/// can start, see and stop local servers without shelling out. Register it with
/// `claude mcp add -s user bollard -- bollard --mcp`.
enum MCPServer {
  static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

  /// Clients show this to the agent up front, even when they load the tools only on demand.
  static let instructions = """
    Bollard starts, finds and stops local servers on this Mac. Prefer it to shell commands:
    - start_server instead of `npm run dev &` with sleep and curl. It finds a free port, waits until the server listens, and returns the real URL or the log of what failed. The server stops with the session.
    - port_owner and list_servers instead of lsof, ps or pgrep. They name the project, branch and agent behind each server.
    - stop_server instead of pkill or kill. It stops one verified process tree. pkill by name also ends servers that belong to other agents.
    Other sessions share this Mac. Do not stop a server you did not start unless the user asks.
    """

  static var tools: [[String: Any]] {
    [
      [
        "name": "start_server",
        "description":
          "Start a dev server, preview or static file server in the background and wait until it listens. Use this instead of running it in a shell with &, sleep and curl. Returns its URL, PID and log path, or the end of the log if it exits. A free port is passed as PORT, so write $PORT in the command when the tool takes a flag, e.g. `npx vite --port $PORT` or `python3 -m http.server $PORT`.",
        "annotations": [
          "readOnlyHint": false, "destructiveHint": true, "idempotentHint": false,
          "openWorldHint": true,
        ],
        "inputSchema": [
          "type": "object",
          "properties": [
            "command": ["type": "string", "description": "Shell command, run in the foreground"],
            "directory": ["type": "string", "description": "Absolute path to run it in"],
            "port": [
              "type": "integer",
              "description":
                "Preferred port, default 3000. The next free one is used if it is taken",
            ],
            "timeout_seconds": [
              "type": "number", "description": "How long to wait, default 60, at most 120",
            ],
            "path": [
              "type": "string",
              "description": "Path to request once it listens, default /, e.g. /api/health",
            ],
            "replace": [
              "type": "boolean",
              "description":
                "Restart: first stop the server this session has on that port, default false",
            ],
            "keep_running": [
              "type": "boolean",
              "description": "Leave it up after this session ends, default false",
            ],
          ], "required": ["command", "directory"], "additionalProperties": false,
        ],
      ],
      [
        "name": "list_servers",
        "description":
          "List the local servers running on this Mac, one line each: URL, project, PID, who started it, branch, folder and any reason not to stop it. Use this instead of lsof or ps. A query also searches background jobs, scripts, agents and apps by project, branch, launcher, :port or pid:PID.",
        "annotations": [
          "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true,
          "openWorldHint": false,
        ],
        "inputSchema": [
          "type": "object",
          "properties": [
            "query": [
              "type": "string", "description": "Filter text, e.g. 3000, next, claude code",
            ],
            "details": [
              "type": "boolean",
              "description":
                "Return full JSON with sockets, memory, CPU and threads for up to 10 matches",
            ],
          ],
        ],
      ],
      [
        "name": "port_owner",
        "description":
          "Find what is using a local TCP or UDP port: the project, folder, PID, command, who started it and any reason not to stop it. Use this instead of lsof -i.",
        "annotations": [
          "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true,
          "openWorldHint": false,
        ],
        "inputSchema": [
          "type": "object", "properties": ["port": ["type": "integer"]], "required": ["port"],
        ],
      ],
      [
        "name": "free_port",
        "description":
          "Find a TCP port nobody is using. start_server already does this for servers it starts. Searches up from the preferred port (default 3000). Checks the loopback and wildcard addresses, so it works even when the process list is unavailable.",
        "annotations": [
          "readOnlyHint": true, "destructiveHint": false, "idempotentHint": false,
          "openWorldHint": false,
        ],
        "inputSchema": [
          "type": "object",
          "properties": [
            "start": ["type": "integer", "description": "First port to try, default 3000"]
          ],
        ],
      ],
      [
        "name": "wait_for_port",
        "description":
          "Wait for a server you started another way, instead of a curl loop. Blocks until a TCP port accepts connections (a server is ready) or, with state free, until it can be bound again (a server has exited). Returns reached true or false after at most timeout_seconds, default 30, capped at 120.",
        "annotations": [
          "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true,
          "openWorldHint": false,
        ],
        "inputSchema": [
          "type": "object",
          "properties": [
            "port": ["type": "integer"],
            "state": ["type": "string", "enum": ["listening", "free"]],
            "timeout_seconds": ["type": "number"],
          ], "required": ["port"],
        ],
      ],
      [
        "name": "share_preview",
        "description":
          "Pin one preview in Bollard on this Mac for 24 hours. Pages Claude Code and Codex agents open and screenshots they take or send already appear on their own, so call this only to pin a specific result. Use an HTTP(S) loopback URL with the exact route, without credentials or auth parameters, or an absolute path to a local PNG, JPEG or WebP screenshot. Stores only a reference. Nothing opens or uploads.",
        "annotations": [
          "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false,
          "openWorldHint": false,
        ],
        "inputSchema": [
          "type": "object",
          "properties": [
            "target": [
              "type": "string", "description": "Loopback URL or absolute screenshot path",
            ],
            "title": ["type": "string", "maxLength": 120, "description": "Short preview name"],
          ], "required": ["target"], "additionalProperties": false,
        ],
      ],
      [
        "name": "stop_server",
        "description":
          "Stop one server or job and its process tree. Use this instead of pkill or kill, which can hit other agents' servers. Includes noninteractive launch wrappers. Targets can be :port, pid:ROOT or an exact project name. A port shared across independent jobs needs an explicit root PID. SIGTERM is the default. Does not end agent sessions, quit apps or target interactive shells or system services.",
        "annotations": [
          "readOnlyHint": false, "destructiveHint": true, "idempotentHint": false,
          "openWorldHint": false,
        ],
        "inputSchema": [
          "type": "object",
          "properties": [
            "target": [
              "type": "string", "description": ":5173, pid:1234 or an exact workload name",
            ],
            "signal": ["type": "string", "enum": ["terminate", "interrupt", "kill"]],
          ], "required": ["target"], "additionalProperties": false,
        ],
      ],
    ]
  }

  static func run() -> Never {
    // The agent can vanish with an answer on its way. Its servers still have to stop.
    signal(SIGPIPE, SIG_IGN)
    let input = Input()
    let scanner = BollardCore.Scanner()
    while let line = input.next() {
      guard !line.isEmpty, let data = line.data(using: .utf8),
        let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { continue }
      let id = message["id"]
      let method = message["method"] as? String ?? ""
      let params = message["params"] as? [String: Any] ?? [:]
      let response: [String: Any]?
      switch method {
      case "initialize":
        response = [
          "protocolVersion": protocolVersions.first { $0 == params["protocolVersion"] as? String }
            ?? protocolVersions[0],
          "capabilities": ["tools": [:]],
          "serverInfo": ["name": "bollard", "version": version],
          "instructions": instructions,
        ]
      case "notifications/initialized", "notifications/cancelled": response = nil
      case "ping": response = [:]
      case "tools/list": response = ["tools": tools]
      case "tools/call":
        // A notification has no response channel. Never run a tool for one.
        guard let id, message["jsonrpc"] as? String == "2.0",
          id is String || (id is NSNumber && CFGetTypeID(id as CFTypeRef) != CFBooleanGetTypeID())
        else { continue }
        let name = params["name"] as? String ?? ""
        if let arguments = (params["arguments"] ?? [String: Any]()) as? [String: Any] {
          response = call(name, arguments, scanner, abandoned: { input.ended })
        } else {
          emit([
            "jsonrpc": "2.0", "id": id,
            "error": ["code": -32602, "message": "Expected a tool argument object."],
          ])
          continue
        }
      default:
        if let id {
          emit([
            "jsonrpc": "2.0", "id": id,
            "error": ["code": -32601, "message": "Method not found: \(method)"],
          ])
        }
        continue
      }
      if let id, let response { emit(["jsonrpc": "2.0", "id": id, "result": response]) }
    }
    AgentServers.stopAll()
    exit(0)
  }

  /// One line an agent can act on. Everything else is in the JSON details.
  static func line(_ w: Workload, command: Bool = false) -> String {
    let home = NSHomeDirectory()
    let folder = w.root.cwd
    var parts = [
      w.url?.absoluteString ?? w.endpoints.filter { !$0.hasPrefix("/") }.joined(separator: " "),
      w.name, w.kind.name, "pid \(w.root.pid)", "started by \(w.origin)",
      w.branch.map { "branch \($0)" } ?? "",
      folder == home || folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder,
      "up \(uptimeText(w.uptime))",
    ]
    if w.tcpPorts.count > 1 {
      parts.append("ports " + w.tcpPorts.map(String.init).joined(separator: " "))
    }
    // The root can be a shell whose source holds what the lead's arguments carry in the clear.
    if command, CommandPrivacy.canRemember(w.lead.args), CommandPrivacy.canRemember(w.root.args) {
      parts.append("command: \(w.lead.command.prefix(300))")
    }
    if let blocked = w.blocked {
      parts.append("cannot stop: \(blocked)")
    } else {
      parts += w.cautions
    }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  static func call(
    _ name: String, _ arguments: [String: Any], _ scanner: BollardCore.Scanner,
    abandoned: () -> Bool
  )
    -> [String: Any]
  {
    func text(_ s: String, error: Bool = false) -> [String: Any] {
      ["content": [["type": "text", "text": s]], "isError": error]
    }
    func number(_ key: String) -> NSNumber? {
      guard let n = arguments[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else {
        return nil
      }
      return n
    }
    func port(_ key: String) -> Int? {
      guard let n = number(key) as? Int, (1...Ports.dynamicEnd).contains(n) else { return nil }
      return n
    }
    switch name {
    case "start_server":
      guard let command = arguments["command"] as? String,
        !command.allSatisfy(\.isWhitespace), !command.contains("\0"),
        let directory = arguments["directory"] as? String, !directory.contains("\0"),
        arguments.keys.allSatisfy({
          [
            "command", "directory", "port", "path", "timeout_seconds", "keep_running", "replace",
          ].contains($0)
        })
      else { return text("Provide a command and an absolute directory.", error: true) }
      guard let start = arguments["port"] == nil ? 3000 : port("port") else {
        return text("port must be a whole number from 1 to 65535", error: true)
      }
      guard
        let seconds = arguments["timeout_seconds"] == nil
          ? 60.0 : number("timeout_seconds")?.doubleValue,
        seconds.isFinite, seconds >= 0
      else { return text("timeout_seconds must be a number, 0 or more", error: true) }
      guard let keep = (arguments["keep_running"] ?? false) as? Bool,
        let replace = (arguments["replace"] ?? false) as? Bool
      else { return text("keep_running and replace must be true or false", error: true) }
      let path = arguments["path"] as? String
      guard arguments["path"] == nil || path?.hasPrefix("/") == true,
        path?.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 }) ?? true
      else { return text("path must start with / and have no spaces", error: true) }
      do {
        let result = try AgentServers.start(
          .init(
            command: command, directory: directory, port: start, path: path,
            timeout: min(seconds, 120), keep: keep, replace: replace), scanner: scanner,
          abandoned: abandoned)
        return text(result.text, error: result.failed)
      } catch { return text(error.localizedDescription, error: true) }
    case "share_preview":
      guard let target = arguments["target"] as? String,
        arguments["title"] == nil || arguments["title"] is String,
        arguments.keys.allSatisfy({ $0 == "target" || $0 == "title" })
      else { return text("Provide a target and optionally a text title.", error: true) }
      do {
        try PreviewShelf.record(target, title: arguments["title"] as? String)
        return text("Preview shared in Bollard for 24 hours.")
      } catch { return text(error.localizedDescription, error: true) }
    case "free_port":
      guard let start = arguments["start"] == nil ? 3000 : port("start") else {
        return text("start must be 1-65535", error: true)
      }
      guard let port = Ports.firstFree(from: start) else {
        return text("No free port from \(start).", error: true)
      }
      return text(String(port))
    case "wait_for_port":
      guard let port = port("port") else {
        return text("port is required and must be 1-65535", error: true)
      }
      guard let state = (arguments["state"] ?? "listening") as? String,
        ["listening", "free"].contains(state),
        let seconds = arguments["timeout_seconds"] == nil
          ? 30.0 : number("timeout_seconds")?.doubleValue,
        seconds.isFinite, seconds >= 0
      else { return text("Use listening or free and a nonnegative timeout.", error: true) }
      let listening = state == "listening"
      let timeout = min(seconds, 120)
      let reached = Ports.wait(for: port, listening: listening, timeout: timeout)
      return text(
        "{\"port\": \(port), \"state\": \"\(listening ? "listening" : "free")\", \"reached\": \(reached)}"
      )
    case "list_servers":
      guard arguments["query"] == nil || arguments["query"] is String else {
        return text("query must be text", error: true)
      }
      guard (arguments["details"] ?? false) is Bool else {
        return text("details must be true or false", error: true)
      }
    case "port_owner":
      guard port("port") != nil else { return text("port must be 1-65535", error: true) }
    case "stop_server":
      guard arguments.keys.allSatisfy({ $0 == "target" || $0 == "signal" }) else {
        return text("Only target and signal are accepted.", error: true)
      }
      guard let target = arguments["target"] as? String else {
        return text("target is required", error: true)
      }
      guard let signal = signals[(arguments["signal"] ?? "terminate") as? String ?? ""] else {
        return text("Use terminate, interrupt or kill.", error: true)
      }
      do {
        if let own = try AgentServers.stop(target, signal) {
          return text(own.text, error: own.failed)
        }
      } catch { return text(error.localizedDescription, error: true) }
    default: return text("Unknown tool \(name)", error: true)
    }
    do {
      let scan = try scanner.scan(apps: openApplications())
      switch name {
      case "list_servers":
        let query = arguments["query"] as? String ?? ""
        let rows = scan.workloads.filter {
          query.isEmpty ? $0.section == .servers : CLI.matches(query, $0)
        }
        if rows.isEmpty { return text(query.isEmpty ? "No servers running." : "No matches.") }
        if arguments["details"] as? Bool == true {
          return rows.count > 10
            ? text("\(rows.count) matches. Narrow the query to 10 or fewer.", error: true)
            : text(try CLI.json(rows))
        }
        var lines = rows.prefix(40).map { line($0) }
        if rows.count > 40 { lines.append("\(rows.count - 40) more. Narrow the query.") }
        return text(lines.joined(separator: "\n"))
      case "port_owner":
        guard let port = arguments["port"] as? Int else {
          return text("port is required", error: true)
        }
        let rows = scan.workloads.filter { $0.ports.contains(port) }
        if rows.isEmpty {
          return text(
            Ports.isFree(port)
              ? "No observed owner of port \(port). TCP is available."
              : "TCP port \(port) is unavailable. Bollard could not verify an owner.")
        }
        return text(rows.map { line($0, command: true) }.joined(separator: "\n"))
      case "stop_server":
        let result = CLI.stop(
          arguments["target"] as! String,
          signals[arguments["signal"] as? String ?? "terminate"]!, in: scan, agents: false)
        return text(
          result.report.joined(separator: "\n"), error: !result.found || result.stillRunning)
      default:
        return text("Unknown tool \(name)", error: true)
      }
    } catch {
      return text(error.localizedDescription, error: true)
    }
  }
  private static let signals: [String: Signal] = [
    "terminate": .terminate, "interrupt": .interrupt, "kill": .kill,
  ]

  /// Reads requests on a thread of its own, so a call that waits can tell the agent has gone.
  private final class Input: Sendable {
    private let state = Mutex<(lines: [String], ended: Bool)>(([], false))
    private let arrived = DispatchSemaphore(value: 0)
    init() {
      Thread.detachNewThread { [self] in
        while let line = readLine(strippingNewline: true) {
          state.withLock { $0.lines.append(line) }
          arrived.signal()
        }
        state.withLock { $0.ended = true }
        arrived.signal()
      }
    }
    var ended: Bool { state.withLock { $0.ended } }
    /// The next request, or nil once the input has ended and every request before that is done.
    func next() -> String? {
      arrived.wait()
      return state.withLock { $0.lines.isEmpty ? nil : $0.lines.removeFirst() }
    }
  }

  static func emit(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
    // The agent may have gone. The loop then ends at the end of its input.
    try? FileHandle.standardOutput.write(contentsOf: data + Data("\n".utf8))
  }
}
