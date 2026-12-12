import BollardCore
import Foundation

func agentChecks() throws {
  func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw SafetyError("Agent checks: \(message)") }
  }
  let fm = FileManager.default
  let root = fm.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("bollard-agents-\(UUID().uuidString)", isDirectory: true)
  let projects = root.appendingPathComponent("projects", isDirectory: true)
  let cwd = root.appendingPathComponent("Atlas/.claude/worktrees/gallery", isDirectory: true)
  try fm.createDirectory(at: cwd.appendingPathComponent("shots"), withIntermediateDirectories: true)
  try fm.createDirectory(
    at: projects.appendingPathComponent("atlas/session/subagents"),
    withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let png = Data(
    base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
  )!
  for name in ["one", "two", "three", "final", "side"] {
    try png.write(to: cwd.appendingPathComponent("shots/\(name).png"))
  }
  let now = Date()
  let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  func line(_ minutesAgo: Double, _ tool: String, _ input: [String: Any], side: Bool = false)
    throws -> String
  {
    let row: [String: Any] = [
      "type": "assistant", "isSidechain": side, "cwd": cwd.path,
      "timestamp": now.addingTimeInterval(-minutesAgo * 60).formatted(style),
      "message": ["content": [["type": "tool_use", "name": tool, "input": input]]],
    ]
    return String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
  }
  let shot = { (name: String) in cwd.appendingPathComponent("shots/\(name).png").path }
  let navigate = "mcp__plugin_playwright_playwright__browser_navigate"
  let capture = "mcp__chrome-devtools__take_screenshot"
  let rows = [
    #"{"type":"api-request-shape","tools":["tool_use","mcp__x__navigate"]}"#,
    #"{"type":"user","message":{"content":"open http://localhost:4191/secret"}}"#,
    try line(30, navigate, ["url": "http://localhost:4191/"]),
    try line(29, navigate, ["url": "https://example.com/gallery"]),
    try line(28, navigate, ["url": "http://localhost:4191/login?token=abc"]),
    try line(
      27, "mcp__Claude_Browser__navigate", ["url": "http://localhost:4191/gallery?view=grid"]),
    try line(26, capture, ["filePath": shot("one")]),
    try line(25, capture, ["filePath": "relative.png"]),
    try line(24, "mcp__safari__screenshot", ["savePath": shot("two")]),
    try line(23, "SendUserFile", ["files": ["shots/final.png", "notes.md"]]),
    try line(22, capture, ["filePath": shot("side")], side: true),
    try line(
      21, "mcp__plugin_playwright_playwright__browser_take_screenshot", ["filename": shot("three")]),
    try line(20, capture, ["filePath": shot("missing")]),
  ]
  let transcript = projects.appendingPathComponent("atlas/session.jsonl")
  try (rows.joined(separator: "\n") + "\n").write(to: transcript, atomically: true, encoding: .utf8)
  try (try line(1, capture, ["filePath": shot("side")]) + "\n").write(
    to: projects.appendingPathComponent("atlas/session/subagents/agent.jsonl"), atomically: true,
    encoding: .utf8)

  var activity = AgentActivity()
  activity.update(root: projects, now: now)
  let routes = activity.visits.map(\.url.absoluteString)
  try check(
    routes == ["http://localhost:4191/gallery?view=grid", "http://localhost:4191/"],
    "keeps only loopback routes without auth parameters, newest first: \(routes)")
  try check(activity.visits.first?.project == "Atlas", "names a worktree after its repository")
  let shots = activity.shots.map { ($0.url.lastPathComponent, $0.sent, $0.hidden) }
  // The latest check is not written yet. It never falls back to an earlier check.
  try check(
    shots.count == 1 && shots[0] == ("final.png", true, 3),
    "shows the sent image and hides earlier checks: \(shots)")

  try png.write(to: URL(fileURLWithPath: shot("missing")))
  activity.update(root: projects, now: now)
  try check(
    activity.shots.contains { $0.url.lastPathComponent == "missing.png" && !$0.sent },
    "a screenshot written after its tool call appears on the next read")

  // Appended lines are read incrementally.
  let handle = try FileHandle(forWritingTo: transcript)
  try handle.seekToEnd()
  try handle.write(
    contentsOf: Data((try line(2, navigate, ["url": "http://localhost:4191/settings"]) + "\n").utf8)
  )
  try handle.close()
  activity.update(root: projects, now: now)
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

  activity.update(root: projects, now: now.addingTimeInterval(2 * 86_400))
  try check(activity.visits.isEmpty && activity.shots.isEmpty, "forgets activity after a day")
}
