import BollardCore
import Foundation

/// Runs the built `Bollard` next to this checks binary, so the CLI flags and MCP framing are
/// exercised as agents call them rather than through the library.
func binaryChecks() throws {
  let binary = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent(
    "Bollard")
  let variable = "BOLLARD_PREVIEW_TEST_ID"
  let testID = UUID().uuidString
  let previous = getenv(variable).map { String(cString: $0) }
  guard setenv(variable, testID, 1) == 0 else {
    throw SafetyError("Cannot isolate preview checks.")
  }
  defer {
    if let previous { setenv(variable, previous, 1) } else { unsetenv(variable) }
  }
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
    "bollard-preview-check-\(testID)")
  guard try PreviewShelf.directory() == folder else {
    throw SafetyError("Preview checks must use a disposable directory.")
  }
  defer { try? FileManager.default.removeItem(at: folder) }

  func run(_ arguments: [String], input: String = "") throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = binary
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging([variable: testID]) { _, id in
      id
    }
    let stdin = Pipe()
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    try process.run()
    stdin.fileHandleForWriting.write(Data(input.utf8))
    try stdin.fileHandleForWriting.close()
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  let help = try run(["--help"])
  precondition(
    help.status == 0 && help.output.contains(":3000") && help.output.contains("pid:1234"),
    "help explains exact stop targets")
  try controlChecks()

  let free = try run(["--free-port", "41000"])
  let port = Int(free.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
  precondition(free.status == 0 && port >= 41000, "--free-port: \(free)")
  let timedOut = try run(["--wait-port", String(port), "0.3"])
  precondition(timedOut.status == 2, "--wait-port on a free port must exit 2: \(timedOut)")
  let none = try run(["--free-port", "70000"])
  precondition(none.status == 1, "--free-port above 65535 is bad usage: \(none)")
  for args in [
    ["--wait-free", "0", "0"], ["--wait-port", "99999", "0"],
    ["--wait-free", String(port), "inf"], ["--free-port", "3000", "extra"],
  ] {
    let response = try run(args)
    precondition(response.status == 1, "invalid port parameters \(args) must fail as usage")
  }

  let route = "http://localhost:\(port)/orders/17?view=grid#items"
  let shared = try run(["--preview", route, "Orders"])
  precondition(shared.status == 0 && shared.output.contains("Preview shared"), "--preview")
  let rejected = try run(["--preview", "https://example.invalid/path"])
  precondition(rejected.status == 1, "reject a non-local preview")
  let extra = try run(["--preview", route, "Orders", "extra"])
  precondition(extra.status == 1, "preview usage")
  let image = folder.appendingPathComponent("Agent result.png")
  let png = Data(
    base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
  )!
  try png.write(to: image)
  let screenshot = try run(["--preview", image.path])
  precondition(screenshot.status == 0, "CLI shares a real PNG")
  let requests = [
    #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
    #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
    #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
    #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"free_port","arguments":{"start":41000}}}"#,
    #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"wait_for_port","arguments":{"port":\#(port),"state":"free","timeout_seconds":1}}}"#,
    #"{"jsonrpc":"2.0","id":5,"method":"nope"}"#,
    #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"share_preview","arguments":{"target":"https://[::1]:41301/review","title":"Review"}}}"#,
    #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"share_preview","arguments":{"target":"http://127.0.0.1/?access_token=fixture-secret"}}}"#,
    #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"share_preview","arguments":{"target":"http://127.0.0.1:41444/ignored"}}}"#,
    #"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"free_port","arguments":{"start":false}}}"#,
    #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"wait_for_port","arguments":{"port":80,"state":"typo","timeout_seconds":0}}}"#,
    #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"port_owner","arguments":{"port":65536}}}"#,
    #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"stop_server","arguments":{"target":"pid:0","dry_run":true}}}"#,
    #"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"list_servers","arguments":{"query":false}}}"#,
    #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"free_port","arguments":[]}}"#,
  ]
  let mcp = try run(["--mcp"], input: requests.joined(separator: "\n") + "\n")
  precondition(mcp.status == 0, "--mcp exit \(mcp.status)")
  var replies: [Int: [String: Any]] = [:]
  for line in mcp.output.split(separator: "\n") {
    let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    replies[object["id"] as! Int] = object
  }
  precondition(replies.count == 13, "one reply per request with an id, none for notifications")
  let initialize = replies[1]?["result"] as? [String: Any]
  precondition(initialize?["protocolVersion"] as? String == "2025-06-18", "negotiated version")
  precondition(
    (initialize?["instructions"] as? String)?.contains("start_server") == true,
    "agents are told when to use the tools")
  let tools = (replies[2]?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
  let names = Set(tools.compactMap { $0["name"] as? String })
  precondition(
    names == [
      "start_server", "list_servers", "port_owner", "stop_server", "free_port", "wait_for_port",
      "share_preview",
    ],
    "tools: \(names)")
  precondition(tools.allSatisfy { $0["annotations"] != nil }, "every tool carries annotations")
  func text(_ id: Int) -> String {
    let result = replies[id]?["result"] as? [String: Any]
    let content = result?["content"] as? [[String: Any]]
    return content?.first?["text"] as? String ?? ""
  }
  precondition(Int(text(3)).map { $0 >= 41000 } == true, "free_port: \(text(3))")
  precondition(text(4).contains("\"reached\": true"), "wait_for_port free: \(text(4))")
  precondition(
    (replies[5]?["error"] as? [String: Any])?["code"] as? Int == -32601, "unknown method error")
  precondition(
    (replies[6]?["result"] as? [String: Any])?["isError"] as? Bool == false,
    "MCP accepts loopback IPv6")
  precondition(
    (replies[7]?["result"] as? [String: Any])?["isError"] as? Bool == true
      && !text(7).contains("fixture-secret"), "MCP rejects auth parameters without echoing them")
  for id in 8...12 {
    precondition(
      (replies[id]?["result"] as? [String: Any])?["isError"] as? Bool == true,
      "invalid tool arguments \(id) must fail")
  }
  precondition(
    (replies[13]?["error"] as? [String: Any])?["code"] as? Int == -32602,
    "invalid tool argument object must fail before invoking the tool")
  try agentServerChecks(run)
  try previewChecks(in: folder, route: route, image: image, binary: binary, testID: testID)
  print("Binary checks passed: ports, MCP initialize, tools, calls and local preview handoff")
}

/// Starts real servers through MCP the way an agent does, then ends the session.
private func agentServerChecks(
  _ run: ([String], String) throws -> (status: Int32, output: String)
) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
    "bollard server check \(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  func session(_ calls: [(String, [String: Any])]) throws -> [(text: String, failed: Bool)] {
    let lines = try calls.enumerated().map { index, call in
      String(
        decoding: try JSONSerialization.data(withJSONObject: [
          "jsonrpc": "2.0", "id": index, "method": "tools/call",
          "params": ["name": call.0, "arguments": call.1],
        ]), as: UTF8.self)
    }
    let reply = try run(["--mcp"], lines.joined(separator: "\n") + "\n")
    return try reply.output.split(separator: "\n").map {
      let object = try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
      let result = object?["result"] as? [String: Any]
      let content = result?["content"] as? [[String: Any]]
      return (content?.first?["text"] as? String ?? "", result?["isError"] as? Bool ?? true)
    }
  }
  let serve = "python3 -m http.server $PORT --bind 127.0.0.1"
  guard let first = Ports.firstFree(from: 42100), let fixed = Ports.firstFree(from: 42200) else {
    throw SafetyError("No free ports for the server checks.")
  }
  let started = try session([
    ("start_server", ["command": serve, "directory": folder.path, "port": first]),
    ("start_server", ["command": serve, "directory": folder.path, "port": first]),
    (
      "start_server",
      [
        "command": "python3 -m http.server \(fixed) --bind 127.0.0.1", "directory": folder.path,
        "port": first,
      ]
    ),
    ("port_owner", ["port": first]),
    ("list_servers", [:]),
    ("start_server", ["command": "echo broken >&2; exit 3", "directory": folder.path]),
    ("start_server", ["command": serve, "directory": "relative"]),
  ])
  precondition(started.count == 7, "one reply per call")
  precondition(
    !started[0].failed && started[0].text.contains("http://localhost:\(first) "),
    "starts on the preferred port: \(started[0].text)")
  precondition(
    !started[1].failed && started[1].text.contains("Port \(first) was taken"),
    "moves past a busy port: \(started[1].text)")
  precondition(
    !started[2].failed && started[2].text.contains("http://localhost:\(fixed) "),
    "reports the port the command really used: \(started[2].text)")
  precondition(
    started[3].text.contains("pid ") && !started[3].text.contains("\n"), "one line per owner")
  precondition(
    started[4].text.contains(":\(first) ") && !started[4].text.hasPrefix("["),
    "the list is short lines, not JSON")
  precondition(
    started[5].failed && started[5].text.contains("status 3")
      && started[5].text.contains("broken"), "a failed start returns its log")
  precondition(started[6].failed, "a relative folder is refused")
  precondition(
    Ports.wait(for: first, listening: false, timeout: 5)
      && Ports.wait(for: fixed, listening: false, timeout: 5),
    "servers stop when the agent session ends")

  let kept = try session([
    (
      "start_server",
      ["command": serve, "directory": folder.path, "port": first, "keep_running": true]
    )
  ])
  precondition(!kept[0].failed && Ports.isListening(first), "a kept server outlives the session")
  let stopped = try session([("stop_server", ["target": ":\(first)"])])
  precondition(!stopped[0].failed && !Ports.isListening(first), "and still stops by port")
}
