import BollardCore
import Foundation

func previewChecks(in folder: URL, route: String, image: URL, binary: URL, testID: String) throws {
  let fm = FileManager.default
  let file = folder.appendingPathComponent("references.json")
  func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw SafetyError("Preview checks: \(message)") }
  }
  let rows = try PreviewShelf.list()
  try check(rows.count == 3, "CLI and MCP write to the same shelf")
  try check(
    rows.contains { $0.title == "Orders" && $0.url.absoluteString == route },
    "exact route, query and fragment")
  try check(
    rows.contains { $0.title == "Review" && $0.url.absoluteString == "https://[::1]:41301/review" },
    "MCP preview")
  try previewBindingChecks(check)
  let attributes = try fm.attributesOfItem(atPath: folder.path)
  let metadata = try fm.attributesOfItem(atPath: file.path)
  try check(
    attributes[.posixPermissions] as? Int == 0o700 && metadata[.posixPermissions] as? Int == 0o600,
    "private directory and file")
  guard let screenshot = rows.first(where: \.isImage) else {
    throw SafetyError("Missing screenshot.")
  }
  try check(
    screenshot.title == image.lastPathComponent && screenshot.url.path == image.path,
    "screenshot is a reference to the original")
  var inspectedImage = false
  let imageURL = try PreviewShelf.resolve(screenshot.id) { _ in
    inspectedImage = true
    return nil
  }
  try check(!inspectedImage && imageURL.url == image, "image references need no server lookup")
  try PreviewShelf.remove(screenshot.id)
  try check(fm.fileExists(atPath: image.path), "removing a reference preserves the screenshot")
  let replacement = try PreviewShelf.record(image.path)
  try Data("not an image".utf8).write(to: image)
  try check((try? PreviewShelf.url(for: replacement.id)) == nil, "revalidate at open time")

  for target in [
    "https://localhost.example.invalid/home", "http://localhost:0", "http://127.0.0.1:65536/",
    "http://localhost@example.invalid", "https://user:pass@localhost/",
    "http://0.0.0.0:8000", "https://[::2]/", "javascript:void(0)", "file:///tmp/image.png",
    "http://localhost/?api_key=fixture", "http://localhost/?to%6ben=fixture",
    "http://localhost/#/view?auth=fixture", "http://localhost/?next=%2F%3Fpassword%3Dfixture",
    "http://localhost/?session_key=fixture",
    "http://localhost/?callback=http%3A%2F%2Fuser%3Apass%40localhost",
    "relative.png", image.path,
  ] {
    try check((try? PreviewShelf.record(target)) == nil, "invalid target accepted: \(target)")
  }
  let latest = try PreviewShelf.record(route, title: "Revised")
  try check(try PreviewShelf.list().count == 2, "repeat shares replace the prior reference")
  try check(try PreviewShelf.url(for: latest.id).absoluteString == route, "resolve reviewed route")

  var raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [[String: Any]]
  raw[0]["date"] = Date().addingTimeInterval(-90_000).timeIntervalSinceReferenceDate
  raw[1]["url"] = "https://example.invalid/"
  try JSONSerialization.data(withJSONObject: raw).write(to: file)
  try check(try PreviewShelf.list().isEmpty, "expire old references and reject edited remote URLs")

  let writers = (0..<5).map { i in
    let task = Process()
    task.executableURL = binary
    task.arguments = ["--preview", "http://127.0.0.1:44000/view/\(i)"]
    task.environment = ProcessInfo.processInfo.environment.merging([
      "BOLLARD_PREVIEW_TEST_ID": testID
    ]) { _, id in id }
    task.standardOutput = FileHandle.nullDevice
    return task
  }
  for writer in writers { try writer.run() }
  for writer in writers {
    writer.waitUntilExit()
    try check(writer.terminationStatus == 0, "concurrent writer failed")
  }
  try check(
    try PreviewShelf.list().count == writers.count, "concurrent handoffs cannot lose updates")
  for i in 0..<25 { try PreviewShelf.record("http://127.0.0.1:44000/build/\(i)") }
  let bounded = try PreviewShelf.list()
  try check(
    bounded.count == 24 && bounded.first?.url.path == "/build/24",
    "bounded shelf with newest reference first")
}

/// Supply only fixture listeners. No socket is created, contacted or taken from another process.
private func previewBindingChecks(_ check: (Bool, String) throws -> Void) throws {
  let route = URL(string: "http://localhost:41283/binding-check?view=grid#items")!
  let owner = Identity(pid: 930001, start: 17, unique: 101, version: 3)
  let v4 = Listener(port: 41283, pid: owner.pid, socket: 12)
  let v6 = Listener(port: 41283, address: "::1", pid: owner.pid, socket: 13)
  let udp = Listener(port: 41283, pid: 930002, transport: .udp, socket: 14)
  let lan = Listener(port: 41283, address: "192.0.2.1", pid: 930003, socket: 15)
  func match(_ listeners: [Listener], _ identity: Identity) -> PreviewServer? {
    PreviewServer.matching(route, listeners: listeners) { _ in identity }
  }
  guard let original = match([v4, v6, udp, lan], owner) else {
    throw SafetyError("Missing fixture server.")
  }
  let saved = try PreviewShelf.record(route.absoluteString) { _ in original }
  let opened = try PreviewShelf.resolve(saved.id) { _ in match([v6, v4, v4], owner) }
  try check(
    opened.url == route && opened.server == original, "persist exact route and listener identity")
  let metadata =
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as! [String: Any]
  try check(
    Set(metadata.keys) == ["id", "date", "url", "title", "serverFingerprint"]
      && (metadata["serverFingerprint"] as? String)?.count == 44,
    "only an opaque digest of process and socket identity is saved")

  func refused(_ current: PreviewServer?) -> Bool {
    (try? PreviewShelf.resolve(saved.id, lookup: { _ in current })) == nil
  }
  try check(refused(nil), "a previously bound server must still be observable")
  for changed in [
    Identity(pid: owner.pid, start: 18, unique: 101, version: 3),
    Identity(pid: owner.pid, start: 17, unique: 102, version: 3),
    Identity(pid: owner.pid, start: 17, unique: 101, version: 4),
  ] {
    let candidate = match([v4, v6], changed)
    try check(candidate != nil && refused(candidate), "PID reuse or exec must invalidate the link")
  }
  var rebound = v4
  rebound.socket += 100
  try check(refused(match([rebound, v6], owner)), "same process reopened a new socket")
  var other = v6
  other.pid = 930004
  let successor = Identity(pid: other.pid, start: 19, unique: 103, version: 1)
  var replacement = v4
  replacement.pid = other.pid
  guard let reused = match([replacement, other], successor) else {
    throw SafetyError("Missing replacement server fixture.")
  }
  try check(refused(reused), "a different process took over the saved port")
  try check(
    try PreviewShelf.list().contains(saved), "refusing a stale link preserves its reference")
  try check(match([v4, other], owner) == nil, "localhost has different IPv4 and IPv6 owners")
  try check(match([lan, udp], owner) == nil, "LAN and UDP listeners do not own a localhost route")
  try check(
    match([v4], Identity(pid: owner.pid, start: 17, unique: 0, version: 3)) == nil,
    "an unknown generation never creates a binding")
  var opaque = v4
  opaque.socket = 0
  try check(match([opaque], owner) == nil, "an unreadable socket never creates a binding")

  let ipv4 = URL(string: "http://127.0.0.2:41283/")!
  let ipv6 = URL(string: "https://[::1]/")!
  let any4 = Listener(port: 41283, address: "0.0.0.0", wildcard: true, pid: owner.pid, socket: 16)
  let any6 = Listener(port: 443, address: "::", wildcard: true, pid: owner.pid, socket: 17)
  try check(
    PreviewServer.matching(ipv4, listeners: [v4, other]) { _ in owner } == nil
      && PreviewServer.matching(ipv4, listeners: [any4, other]) { _ in owner } != nil
      && PreviewServer.matching(ipv6, listeners: [any6]) { _ in owner } != nil,
    "explicit loopback routes honor literal address, socket family and HTTPS default port")

  let renewed = try PreviewShelf.record(route.absoluteString) { _ in reused }
  let fresh = try PreviewShelf.resolve(renewed.id) { _ in reused }
  try check(
    fresh.server == reused && renewed.id != saved.id && refused(reused),
    "explicitly sharing the replacement creates a new reference without reviving the old one")
  let later = try PreviewShelf.record(route.absoluteString) { _ in nil }
  try check(
    try PreviewShelf.url(for: later.id) == route, "pre-start routes remain available offline")
  for candidate: PreviewServer? in [nil, match([v4, other], owner)] {
    do {
      _ = try PreviewShelf.resolve(later.id) { _ in candidate }
      throw SafetyError("An absent or ambiguous endpoint unexpectedly opened.")
    } catch let error as SafetyError {
      try check(
        error.localizedDescription.contains("Preview unavailable"),
        "missing and ambiguous ownership must explain why the preview cannot open")
    }
  }
  try check(try PreviewShelf.list().contains(later), "failed opens preserve an unbound reference")
  let started = try PreviewShelf.resolve(later.id) { _ in original }
  let disk = try PreviewShelf.list().first { $0.id == later.id }
  try check(
    started.url == route && started.server == original && disk != later && disk?.url == route
      && disk?.date == later.date && disk?.title == later.title,
    "the first verified open persists a binding without renewing or replacing the reference")
  try check(
    (try? PreviewShelf.resolve(later.id, lookup: { _ in reused })) == nil,
    "a replacement cannot inherit a pre-start route after its first successful open")
  try check(
    try PreviewShelf.resolve(later.id) { _ in original }.server == original,
    "a rejected replacement leaves the original binding intact")

  // Interleave a second shelf operation inside the lookup to exercise the exact read/write gap.
  let racing = try PreviewShelf.record(route.absoluteString) { _ in nil }
  var first: PreviewServer?
  let lostRace = try? PreviewShelf.resolve(racing.id) { _ in
    first = try PreviewShelf.resolve(racing.id) { _ in original }.server
    return reused
  }
  try check(
    first == original && lostRace == nil,
    "two simultaneous first opens cannot bind the same route to different owners")
  let afterRace = try PreviewShelf.resolve(racing.id) { _ in original }
  try check(afterRace.server == original, "the winning binding survives the stale lookup")

  let removing = try PreviewShelf.record(route.absoluteString) { _ in nil }
  let removed = try? PreviewShelf.resolve(removing.id) { _ in
    try PreviewShelf.remove(removing.id)
    return original
  }
  let afterRemoval = try PreviewShelf.list()
  try check(
    removed == nil && !afterRemoval.contains { $0.id == removing.id },
    "a concurrent removal is never undone by the first open")

  let replacing = try PreviewShelf.record(route.absoluteString) { _ in nil }
  var transferred: SharedPreview?
  let replaced = try? PreviewShelf.resolve(replacing.id) { _ in
    transferred = try PreviewShelf.record(route.absoluteString, title: "Replacement") { _ in reused
    }
    return original
  }
  guard let transferred else { throw SafetyError("Missing re-shared preview.") }
  let newer = try PreviewShelf.resolve(transferred.id) { _ in reused }
  try check(
    replaced == nil && newer.server == reused && transferred.id != replacing.id,
    "a concurrent re-share owns its new identity and rejects the pending open")
  try PreviewShelf.remove(transferred.id)
  try check(
    try PreviewShelf.list() == afterRemoval,
    "binding and re-sharing leave unrelated links and screenshots intact")
}
