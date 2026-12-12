import BollardCore
import Foundation

func captureChecks() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("bollard-captures-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
  let png = Data(
    base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
  )!

  func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw SafetyError("Capture checks: \(message)") }
  }
  @discardableResult
  func write(_ path: String, age: Double = 60, data: Data? = nil) throws -> URL {
    let url = root.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try (data ?? png).write(to: url, options: .atomic)
    try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
    return url
  }
  let shots = { ProjectCaptures.recent(root: root, now: now) }
  let original = try write("Atlas/web/home.PNG", age: 1)
  try write("Atlas/image.png", age: 2)
  try write("Atlas/not-an-image.jpg", age: 3, data: Data("fixture".utf8))
  try write("Atlas/stale.png", age: 86_400)
  try write("Atlas/future.png", age: -1)
  try write("Atlas/empty.png", data: Data())
  try write("Atlas/other.gif")
  try write("Atlas/.hidden.png")
  try write(".hidden/photo.png")
  try write("Atlas/web/deeper/too-deep.png")
  try write("loose.png")
  let folder = root.appendingPathComponent("Atlas")
  let alias = root.appendingPathComponent("linked-project")
  try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
  try fm.createSymbolicLink(
    at: folder.appendingPathComponent("linked.png"), withDestinationURL: original)
  try fm.createSymbolicLink(
    at: folder.appendingPathComponent("run"),
    withDestinationURL: original.deletingLastPathComponent())
  try check(ProjectCaptures.recent(root: alias, now: now).isEmpty, "skip a symlink root")
  let items = shots()
  try check(
    items.map { $0.url.lastPathComponent } == ["home.PNG", "image.png", "not-an-image.jpg"],
    "only recent metadata from a project or one run subfolder")
  try check(items.allSatisfy { $0.project == "Atlas" }, "retain the project for nested captures")
  try check(
    try items[0].verifiedURL().resolvingSymlinksInPath().path
      == original.resolvingSymlinksInPath().path, "resolve an unchanged image")
  try check((try? items[2].verifiedURL()) == nil, "only decode and reject disguised files at open")
  try check(
    ProjectCaptures.recent(root: root, now: now.addingTimeInterval(86_402)).isEmpty,
    "expire captures without persisting them")

  try write("Atlas/web/home.PNG", age: 1)
  try check(
    (try? items[0].verifiedURL()) == nil, "reject a replacement even at equal size and mtime")
  let updated = shots()
  try check(items[0].id != updated[0].id, "refresh thumbnails on replacement")
  let anchor = items[0]
  try check(
    try ProjectCaptures.focused(anchor, now: now).files == updated,
    "follow a same-name replacement from an older capture identity")
  try write("Unrelated/image.png", age: 0)
  let fresh = try write("Atlas/new-run/latest.png", age: 0)
  let focused = try ProjectCaptures.focused(anchor, now: now).files
  try check(
    focused.count == updated.count + 1 && focused.first?.url.lastPathComponent == "latest.png"
      && focused.allSatisfy { $0.project == "Atlas" },
    "a new run appears in the original project without including a newer sibling project")
  try fm.removeItem(at: root.appendingPathComponent("Unrelated"))
  try fm.removeItem(at: fresh)
  try fm.removeItem(at: original)
  try check(
    try ProjectCaptures.focused(anchor, now: now).files.map(\.id) == updated.dropFirst().map(\.id),
    "deleting the original selection leaves a usable project watch")
  try check(
    try ProjectCaptures.focused(anchor, now: now.addingTimeInterval(86_402)).files.isEmpty,
    "an empty gallery does not revive expired screenshots")
  try write("Atlas/web/home.PNG", age: 1)
  let restored = shots()
  let moved = root.appendingPathComponent(".moved")
  try fm.moveItem(at: folder, to: moved)
  try fm.createSymbolicLink(at: folder, withDestinationURL: moved)
  try check((try? restored[0].verifiedURL()) == nil, "reject a project swapped for a link")
  try check(
    (try? ProjectCaptures.focused(anchor, now: now)) == nil,
    "stop following a symlink substitution")
  try check(shots().isEmpty, "skip linked and hidden folders")
  try fm.removeItem(at: folder)
  try write("Atlas/other.png", age: 0)
  try check(
    (try? ProjectCaptures.focused(anchor, now: now)) == nil,
    "do not follow a different project recreated at the same path")
  try fm.removeItem(at: folder)

  for index in 0..<13 {
    try write("Project-\(index)/frame.png", age: Double(index + 1))
    try write("Project-0/run/frame-\(String(format: "%02d", index)).png", age: 30)
  }
  let limited = shots()
  try check(
    Set(limited.map(\.project)).count == 12 && !limited.contains { $0.project == "Project-12" },
    "rank projects by newest screenshot")
  let first = limited.filter { $0.project == "Project-0" }
  try check(
    try ProjectCaptures.focused(first[0], now: now).files == first,
    "focused discovery uses the same bounded order as the strip")
  try check(
    first.count == 12 && first.last?.url.lastPathComponent == "frame-10.png",
    "cap each project across folders with deterministic tie breaking")
  try check(
    limited.map(\.date) == limited.map(\.date).sorted(by: >) && limited == shots(),
    "flatten newest first with stable identities")
}
