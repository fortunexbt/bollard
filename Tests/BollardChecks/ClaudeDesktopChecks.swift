import BollardCore
import Foundation

func claudeDesktopChecks() throws {
  func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw SafetyError("Claude desktop checks: \(message)") }
  }
  let fm = FileManager.default
  let root = fm.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("bollard-claude-desktop-\(UUID().uuidString)", isDirectory: true)
  let folder = root.appendingPathComponent(
    UUID().uuidString.lowercased() + "/" + UUID().uuidString.lowercased(), isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let now = Date().timeIntervalSince1970 * 1000
  @discardableResult
  func record(
    _ local: String, cli: UUID?, last: UUID? = nil, title: String? = nil,
    archived: Bool = false, activity: Double = now, file: String? = nil
  ) throws -> URL {
    var row: [String: Any] = [
      "sessionId": local, "isArchived": archived, "lastActivityAt": activity,
      "cwd": "/tmp/Atlas", "messages": [["role": "user", "content": "not read"]],
    ]
    if let cli { row["cliSessionId"] = cli.uuidString.lowercased() }
    if let last { row["lastAssistantCliSessionId"] = last.uuidString.lowercased() }
    if let title { row["title"] = title }
    let url = folder.appendingPathComponent(file ?? local + ".json")
    try JSONSerialization.data(withJSONObject: row).write(to: url)
    return url
  }

  let direct = UUID()
  let started = UUID()
  let resumed = UUID()
  let archived = UUID()
  let invalid = UUID()
  let long = UUID()
  let stray = UUID()
  let shared = UUID()
  let atlas = try record("local_atlas-1", cli: direct, title: "Atlas\ngallery")
  try record("local_orbit-2", cli: started, last: resumed, title: "Orbit")
  try record("local_old-3", cli: archived, archived: true)
  try record("local_bad id", cli: invalid)
  try record("local_" + String(repeating: "a", count: 65), cli: long)
  try record("local_misnamed-4", cli: invalid, file: "local_other-4.json")
  try record("local_stray-5", cli: stray, file: "scheduled-tasks.json")
  try record("local_older-6", cli: shared, title: "Older", activity: now - 60_000)
  try record("local_newer-7", cli: shared, title: "Newer", activity: now)

  var reader = ClaudeDesktopSessions()
  reader.update(root: root)
  try check(reader.links[direct]?.id == "local_atlas-1", "a record matches by its CLI session")
  try check(reader.links[direct]?.title == "Atlas gallery", "a title is one plain line")
  try check(
    reader.links[resumed]?.id == "local_orbit-2" && reader.links[started]?.id == "local_orbit-2",
    "a resumed session matches by its last assistant CLI session")
  try check(reader.links[archived] == nil, "archived sessions are skipped")
  try check(reader.links[invalid] == nil, "an invalid or misnamed desktop ID is rejected")
  try check(reader.links[long] == nil, "a desktop ID longer than 64 characters is rejected")
  try check(reader.links[stray] == nil, "only local_*.json records are read")
  try check(reader.links[shared]?.title == "Newer", "the most recently active record wins")
  try check(reader.links.count == 4, "no other record produces a link")
  try check(
    reader.links[direct]?.url?.absoluteString == "claude://code/continue?session=local_atlas-1",
    "the link continues the desktop session")
  try check(reader.decoded == 8, "each record is decoded once")

  reader.update(root: root)
  try check(
    reader.decoded == 0 && reader.links[direct]?.id == "local_atlas-1",
    "an unchanged refresh reuses the cache")

  try record("local_atlas-1", cli: direct, title: "Atlas checkout")
  try fm.setAttributes(
    [.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: atlas.path)
  try fm.removeItem(at: folder.appendingPathComponent("local_orbit-2.json"))
  reader.update(root: root)
  try check(
    reader.decoded == 1 && reader.links[direct]?.title == "Atlas checkout",
    "a changed record is decoded again")
  try check(reader.links[resumed] == nil, "a removed record drops its link")

  var empty = ClaudeDesktopSessions()
  empty.update(root: root.appendingPathComponent("missing", isDirectory: true))
  try check(empty.links.isEmpty, "a missing folder has no links")
}
