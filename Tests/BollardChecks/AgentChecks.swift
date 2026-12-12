import BollardCore
import Foundation

func agentChecks() throws {
  func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw SafetyError("Agent checks: \(message)") }
  }
  let fm = FileManager.default
  let root = fm.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("bollard-agents-\(UUID().uuidString)", isDirectory: true)
  let claudeRoot = root.appendingPathComponent("claude", isDirectory: true)
  let codexRoot = root.appendingPathComponent("codex", isDirectory: true)
  let cache = root.appendingPathComponent("cache", isDirectory: true)
  let cwd = root.appendingPathComponent("Atlas/.claude/worktrees/gallery", isDirectory: true)
  let shots = cwd.appendingPathComponent("shots", isDirectory: true)
  let codexDay = codexRoot.appendingPathComponent("2026/12/12", isDirectory: true)
  for folder in [shots, claudeRoot.appendingPathComponent("atlas/session/subagents"), codexDay] {
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  defer { try? fm.removeItem(at: root) }
  let encoded =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
  let png = Data(base64Encoded: encoded)!
  for name in ["one", "two", "three", "four", "final", "home", "side", "desk", "phone", "sub"] {
    try png.write(to: shots.appendingPathComponent("\(name).png"))
  }
  let shot = { (name: String) in shots.appendingPathComponent("\(name).png").path }
  let now = Date()
  let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  let stamp = { (minutes: Double) in now.addingTimeInterval(-minutes * 60).formatted(style) }
  func json(_ row: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
  }
  func claude(_ minutes: Double, _ blocks: [[String: Any]], side: Bool = false) throws -> String {
    try json([
      "type": "assistant", "isSidechain": side, "cwd": cwd.path, "timestamp": stamp(minutes),
      "message": ["content": blocks],
    ])
  }
  func call(
    _ minutes: Double, _ tool: String, _ input: [String: Any], id: String = "x", side: Bool = false
  ) throws -> String {
    try claude(minutes, [["type": "tool_use", "id": id, "name": tool, "input": input]], side: side)
  }
  func result(_ id: String) throws -> String {
    let image: [String: Any] = [
      "type": "image", "source": ["type": "base64", "media_type": "image/png", "data": encoded],
    ]
    return try json([
      "type": "user", "isSidechain": false,
      "message": ["content": [["type": "tool_result", "tool_use_id": id, "content": [image]]]],
    ])
  }
  let navigate = "mcp__plugin_playwright_playwright__browser_navigate"
  let capture = "mcp__chrome-devtools__take_screenshot"
  let script =
    "node -e \"await page.goto('http://127.0.0.1:4191/checkout');"
    + " await page.screenshot({ path: '\(shot("four"))' })\""
  let rows = [
    #"{"type":"api-request-shape","tools":["tool_use","mcp__x__navigate"]}"#,
    #"{"type":"user","message":{"content":"open http://localhost:4191/secret"}}"#,
    try call(30, navigate, ["url": "http://localhost:4191/"]),
    try call(29, navigate, ["url": "https://example.com/gallery"]),
    try call(28, navigate, ["url": "http://localhost:4191/login?token=abc"]),
    try call(
      27, "mcp__Claude_Browser__browser_batch",
      [
        "actions": [
          ["name": "navigate", "input": ["url": "http://localhost:4191/gallery?view=grid"]]
        ]
      ]),
    try call(26, capture, ["filePath": shot("one")]),
    try call(25, capture, ["filePath": "relative.png"]),
    try call(24, "mcp__safari__screenshot", ["savePath": shot("two")]),
    try call(23, "SendUserFile", ["files": ["shots/final.png", "notes.md"]]),
    try call(22, capture, ["filePath": shot("side")], side: true),
    try call(
      21, "mcp__plugin_playwright_playwright__browser_take_screenshot",
      ["filename": shot("three")]),
    try call(20, "Bash", ["command": script]),
    try call(19, capture, [:], id: "toolu_inline"),
    try result("toolu_inline"),
    try call(18, "mcp__computer-use__app_screenshot", ["app": "Slack"], id: "toolu_desk"),
    try result("toolu_desk"),
    try call(17, "Read", ["file_path": shot("missing")]),
    try claude(16, [["type": "text", "text": "Done. ![Home](\(shot("home")))"]]),
  ]
  let transcript = claudeRoot.appendingPathComponent("atlas/session.jsonl")
  try (rows.joined(separator: "\n") + "\n").write(
    to: transcript, atomically: true, encoding: .utf8)
  try (try call(1, "SendUserFile", ["files": [shot("side")]]) + "\n").write(
    to: claudeRoot.appendingPathComponent("atlas/session/subagents/agent.jsonl"),
    atomically: true, encoding: .utf8)

  func codex(_ minutes: Double, _ type: String, _ payload: [String: Any]) throws -> String {
    // Codex writes the timestamp first, which the reader relies on for large image lines.
    let body = try json(["type": type, "payload": payload])
    return #"{"timestamp":""# + stamp(minutes) + #"","# + body.dropFirst()
  }
  let exec =
    "await page.goto(`http://localhost:3000/checkout`);"
    + " await page.screenshot({ path: '\(shot("desk"))' });"
  let rollout = [
    try codex(12, "session_meta", ["id": "a", "cwd": "/Users/demo/Projects/Orbit"]),
    try codex(10, "response_item", ["type": "custom_tool_call", "name": "exec", "input": exec]),
    try codex(
      9, "response_item",
      [
        "type": "custom_tool_call_output", "call_id": "c",
        "output": [
          ["type": "input_text", "text": ""],
          ["type": "input_image", "image_url": "data:image/png;base64," + encoded],
        ],
      ]),
    try codex(
      8, "response_item",
      [
        "type": "message", "role": "assistant",
        "content": [["type": "output_text", "text": "Checkout ![Phone](\(shot("phone")))"]],
      ]),
  ]
  try (rollout.joined(separator: "\n") + "\n").write(
    to: codexDay.appendingPathComponent("rollout-a.jsonl"), atomically: true, encoding: .utf8)
  let helper = [
    try codex(5, "session_meta", ["id": "b", "source": ["subagent": ["depth": 1]]]),
    try codex(
      4, "response_item",
      [
        "type": "message", "role": "assistant",
        "content": [["type": "output_text", "text": "![Sub](\(shot("sub")))"]],
      ]),
  ]
  try (helper.joined(separator: "\n") + "\n").write(
    to: codexDay.appendingPathComponent("rollout-b.jsonl"), atomically: true, encoding: .utf8)

  var activity = AgentActivity()
  func update(_ at: Date = now) {
    activity.update(claude: claudeRoot, codex: codexRoot, cache: cache, now: at)
  }
  update()
  let routes = activity.visits.map { "\($0.agent) \($0.url.absoluteString)" }
  try check(
    routes == [
      "Codex http://localhost:3000/checkout", "Claude Code http://127.0.0.1:4191/checkout",
      "Claude Code http://localhost:4191/gallery?view=grid",
      "Claude Code http://localhost:4191/",
    ],
    "reads loopback routes from tools, batches and scripts, without auth parameters: \(routes)")
  try check(
    activity.visits.first?.project == "Orbit" && activity.visits.last?.project == "Atlas",
    "names a session after its repository")
  func summary() -> [String] {
    activity.shots.map { item in
      let name =
        item.url.deletingLastPathComponent().path == cache.path
        ? "inline" : item.url.deletingPathExtension().lastPathComponent
      return "\(item.agent == "Codex" ? "codex" : "claude") \(name) \(item.sent) \(item.hidden)"
    }.sorted()
  }
  // The newest check, a Read of a missing file, falls back to the inline screenshot before it.
  try check(
    summary() == [
      "claude final true 5", "claude home true 5", "claude inline false 5",
      "codex inline false 1", "codex phone true 1",
    ],
    "shows sent images and the newest available check, hiding earlier ones: \(summary())")
  let cached = try fm.contentsOfDirectory(atPath: cache.path)
  let mode = try fm.attributesOfItem(atPath: cache.path)[.posixPermissions] as? Int
  try check(
    cached.count == 2 && mode == 0o700
      && PreviewShelf.image(at: cache.appendingPathComponent(cached[0]).path) != nil,
    "copies only the shown inline images to a private cache: \(cached)")

  try png.write(to: URL(fileURLWithPath: shot("missing")))
  update()
  try check(
    summary().contains("claude missing false 5") && !summary().contains("claude inline false 5"),
    "a screenshot written after its tool call replaces the fallback: \(summary())")

  let handle = try FileHandle(forWritingTo: transcript)
  try handle.seekToEnd()
  let appended = try call(2, navigate, ["url": "http://localhost:4191/settings"]) + "\n"
  try handle.write(contentsOf: Data(appended.utf8))
  try handle.close()
  update()
  try check(
    activity.visits.first?.url.absoluteString == "http://localhost:4191/settings",
    "reads appended tool calls")

  // A visit counts only for the process that was listening when the agent opened it.
  func server(started minutesAgo: Double) -> Workload? {
    let start = UInt64(now.addingTimeInterval(-minutesAgo * 60).timeIntervalSince1970 * 1e6)
    let vite = Proc(
      pid: 903001, parent: 1, start: start, path: "/opt/homebrew/bin/node",
      args: ["node", "/demo/node_modules/.bin/vite", "--port", "4191"])
    return Policy.workloads(
      [vite.pid: vite], listeners: [PolicyTests().l(4191, vite.pid)], checkout: { _ in nil }
    ).first { $0.pagePorts == [4191] }
  }
  guard let earlier = server(started: 60), let later = server(started: 1) else {
    throw SafetyError("Agent checks: missing server fixture")
  }
  try check(
    earlier.agentVisit(activity.visits, port: 4191)?.url.path == "/settings",
    "opens a long-running server at the agent's latest page")
  try check(
    later.agentVisit(activity.visits, port: 4191) == nil,
    "ignores visits from before a new process took the port")
  try check(earlier.agentVisit(activity.visits, port: 4192) == nil, "matches the port")

  update(now.addingTimeInterval(2 * 86_400))
  try check(
    activity.visits.isEmpty && activity.shots.isEmpty
      && (try fm.contentsOfDirectory(atPath: cache.path)).isEmpty,
    "forgets activity and cached images after a day")
}
