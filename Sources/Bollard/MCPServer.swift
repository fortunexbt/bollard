import BollardCore
import Foundation

/// Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0), so coding agents
/// can see and stop local servers without shelling out. Register it with
/// `claude mcp add -s user bollard -- bollard --mcp`.
enum MCPServer {
  static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

  static var tools: [[String: Any]] {
    [
      [
        "name": "list_servers",
        "description":
          "List detected dev servers, background jobs, scripts, agents and apps on this Mac. Includes process IDs, ports, sockets, paths, eligible command lines and cautions. Filter by project, branch, launcher, :port or pid:PID.",
        "annotations": [
          "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true,
          "openWorldHint": false,
        ],
        "inputSchema": [
          "type": "object",
          "properties": [
            "query": ["type": "string", "description": "Filter text, e.g. 3000, next, claude code"]
          ],
        ],
      ],
      [
        "name": "port_owner",
        "description":
          "Find observed TCP or UDP owners of a local port, including the process, project directory, command where available and applicable stop restrictions.",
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
          "Find a TCP port nobody is using, starting at the preferred port (default 3000) and counting up. Checks the loopback and wildcard addresses, so it works even when the process list is unavailable.",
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
          "Block until a TCP port accepts connections (a server is ready) or, with state free, until it can be bound again (a server has exited). Returns reached true or false after at most timeout_seconds, default 30, capped at 120.",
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
          "Stop a workload and its process tree, including noninteractive launch wrappers. Targets can be :port, pid:ROOT or an exact project name. Inspect the group first. A port shared across independent jobs needs an explicit root PID. SIGTERM is the default. Does not end agent sessions, quit apps or target interactive shells or system services.",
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
    let scanner = BollardCore.Scanner()
    while let line = readLine(strippingNewline: true) {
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
          response = call(name, arguments, scanner)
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
    exit(0)
  }
  static func call(_ name: String, _ arguments: [String: Any], _ scanner: BollardCore.Scanner)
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
    case "port_owner":
      guard port("port") != nil else { return text("port must be 1-65535", error: true) }
    case "stop_server":
      guard arguments.keys.allSatisfy({ $0 == "target" || $0 == "signal" }) else {
        return text("Only target and signal are accepted.", error: true)
      }
    default: return text("Unknown tool \(name)", error: true)
    }
    do {
      let scan = try scanner.scan(apps: openApplications())
      switch name {
      case "list_servers":
        let query = arguments["query"] as? String ?? ""
        let rows = scan.workloads.filter { query.isEmpty || CLI.matches(query, $0) }
        return text(rows.isEmpty ? "No matching workloads." : try CLI.json(rows))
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
        return text(try CLI.json(rows))
      case "stop_server":
        guard let target = arguments["target"] as? String else {
          return text("target is required", error: true)
        }
        let signal: Signal
        switch (arguments["signal"] ?? "terminate") as? String {
        case "kill": signal = .kill
        case "interrupt": signal = .interrupt
        case "terminate": signal = .terminate
        default: return text("Use terminate, interrupt or kill.", error: true)
        }
        let result = CLI.stop(target, signal, in: scan, agents: false)
        return text(
          result.report.joined(separator: "\n"), error: !result.found || result.stillRunning)
      default:
        return text("Unknown tool \(name)", error: true)
      }
    } catch {
      return text(error.localizedDescription, error: true)
    }
  }
  static func emit(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
  }
}
