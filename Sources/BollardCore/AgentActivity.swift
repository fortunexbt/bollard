import Darwin
import Foundation

/// A loopback page a coding agent opened in a browser tool.
public struct AgentVisit: Sendable, Hashable {
  public let url: URL
  public let date: Date
  public let project: String
}

/// A screenshot file a coding agent saved or sent to the user.
public struct AgentShot: Sendable, Hashable, Identifiable {
  public let url: URL
  public let date: Date
  public let project: String
  /// Sent to the user on purpose, rather than the session's latest check.
  public let sent: Bool
  /// Other screenshots from the same session that are left out as intermediate checks.
  public let hidden: Int
  public var id: String { "agent-shot:" + url.path }
}

/// Reads what Claude Code agents looked at from their local transcripts, so a preview needs no
/// share step. Only assistant tool calls to browser and screenshot tools are decoded, for their
/// URLs and file paths. Message text, tool results and inline image data are never parsed.
public struct AgentActivity: Sendable {
  public private(set) var visits: [AgentVisit] = []
  public private(set) var shots: [AgentShot] = []
  private var transcripts: [String: Transcript] = [:]

  private static let lifetime: TimeInterval = 86_400
  private static let firstRead = 8 * 1_048_576
  private static let readLimit = 32 * 1_048_576
  private static let lineLimit = 256 * 1024

  public init() {}

  private struct Transcript: Sendable {
    var device: dev_t
    var inode: ino_t
    var offset: Int64
    var project = ""
    var visits: [AgentVisit] = []
    var shots: [(path: String, date: Date)] = []
    var sent: [(path: String, date: Date)] = []
  }

  public mutating func update(
    root: URL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".claude/projects", isDirectory: true),
    now: Date = Date()
  ) {
    var next: [String: Transcript] = [:]
    for file in Self.recent(root, now: now) {
      var state = transcripts[file.url.path]
      if state?.device != file.info.st_dev || state?.inode != file.info.st_ino
        || (state?.offset ?? 0) > Int64(file.info.st_size)
      {
        state = nil
      }
      var current =
        state
        ?? Transcript(
          device: file.info.st_dev, inode: file.info.st_ino,
          offset: max(0, Int64(file.info.st_size) - Int64(Self.firstRead)))
      Self.read(file.url, into: &current, size: Int64(file.info.st_size), fresh: state == nil)
      next[file.url.path] = current
    }
    transcripts = next
    summarize(now: now)
  }

  private mutating func summarize(now: Date) {
    func fresh(_ date: Date) -> Bool { (0..<Self.lifetime).contains(now.timeIntervalSince(date)) }
    var seen = Set<URL>()
    visits = transcripts.values.flatMap(\.visits).filter { fresh($0.date) }
      .sorted { $0.date > $1.date }.filter { seen.insert($0.url).inserted }
    var paths = Set<String>()
    var result: [AgentShot] = []
    for t in transcripts.values {
      let checks = t.shots.filter { fresh($0.date) }
      // What the agent sent is what it meant the user to see. Otherwise its latest check stands
      // in for the result, and earlier checks only count toward the hidden total.
      var chosen = t.sent.filter { fresh($0.date) }.reversed().map { ($0.path, $0.date, true) }
      if let last = checks.last, !chosen.contains(where: { $0.0 == last.path }) {
        chosen.append((last.path, last.date, false))
      }
      chosen = Array(chosen.prefix(6))
      let shown = Set(chosen.map(\.0))
      let hidden = Set(checks.map(\.path)).subtracting(shown).count
      for (path, date, sent) in chosen where paths.insert(path).inserted {
        guard let url = PreviewShelf.image(at: path), Self.owned(path) else { continue }
        result.append(
          AgentShot(url: url, date: date, project: t.project, sent: sent, hidden: hidden))
      }
    }
    shots = result.sorted { $0.date == $1.date ? $0.url.path < $1.url.path : $0.date > $1.date }
  }

  private static func owned(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && info.st_uid == getuid()
  }

  private static func recent(_ root: URL, now: Date) -> [(url: URL, info: stat)] {
    let fm = FileManager.default
    guard let projects = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    else { return [] }
    var found: [(url: URL, info: stat)] = []
    var remaining = 4096
    // Subagent transcripts live one level deeper and are intermediate work by design.
    for project in projects.prefix(512) where remaining > 0 {
      guard let files = try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: nil)
      else { continue }
      for url in files.prefix(remaining) where url.pathExtension == "jsonl" {
        remaining -= 1
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_uid == getuid(), info.st_size > 0
        else { continue }
        let modified = Double(info.st_mtimespec.tv_sec)
        guard now.timeIntervalSince1970 - modified < lifetime else { continue }
        found.append((url, info))
      }
    }
    return Array(
      found.sorted { $0.info.st_mtimespec.tv_sec > $1.info.st_mtimespec.tv_sec }.prefix(12))
  }

  private static func read(_ url: URL, into t: inout Transcript, size: Int64, fresh: Bool) {
    guard size > t.offset else { return }
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_dev == t.device, info.st_ino == t.inode,
      info.st_mode & S_IFMT == S_IFREG
    else { return }
    let length = Int(min(size - t.offset, Int64(readLimit)))
    var data = Data(count: length)
    let count = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, length, off_t(t.offset)) }
    guard count > 0 else { return }
    data = data.prefix(count)
    // Keep a partial last line for the next read. A first read may start mid-line.
    guard let end = data.lastIndex(of: 10) else { return }
    var lines = data[..<end].split(separator: 10, omittingEmptySubsequences: true)
    if fresh && t.offset > 0 && !lines.isEmpty { lines.removeFirst() }
    t.offset += Int64(end + 1)
    for line in lines where line.count <= lineLimit {
      record(line, into: &t)
    }
    t.visits = Array(t.visits.suffix(64))
    t.shots = Array(t.shots.suffix(64))
    t.sent = Array(t.sent.suffix(24))
  }

  private static let assistant = Data(#""type":"assistant""#.utf8)
  private static let toolUse = Data(#""tool_use""#.utf8)
  private static let stamps = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

  private static func record(_ line: Data, into t: inout Transcript) {
    guard line.range(of: toolUse) != nil, line.range(of: assistant) != nil,
      let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      row["type"] as? String == "assistant", row["isSidechain"] as? Bool != true,
      let stamp = row["timestamp"] as? String, let date = try? stamps.parse(stamp),
      let message = row["message"] as? [String: Any],
      let blocks = message["content"] as? [[String: Any]]
    else { return }
    let cwd = (row["cwd"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil }
    if let cwd { t.project = project(cwd) }
    for block in blocks where block["type"] as? String == "tool_use" {
      guard let name = block["name"] as? String, let input = block["input"] as? [String: Any]
      else { continue }
      switch tool(name) {
      case .page:
        guard let text = input["url"] as? String, text.lowercased().hasPrefix("http"),
          let url = PreviewShelf.localRoute(text)
        else { continue }
        t.visits.removeAll { $0.url == url }
        t.visits.append(AgentVisit(url: url, date: date, project: t.project))
      case .screenshot:
        for key in ["filePath", "filename", "savePath", "path"] {
          if let path = input[key] as? String, path.hasPrefix("/"), image(path) {
            t.shots.append((path, date))
            break
          }
        }
      case .send:
        for file in input["files"] as? [String] ?? [] {
          let path = file.hasPrefix("/") ? file : cwd.map { $0 + "/" + file } ?? ""
          let clean = (path as NSString).standardizingPath
          if clean.hasPrefix("/"), image(clean) {
            t.sent.removeAll { $0.path == clean }
            t.sent.append((clean, date))
          }
        }
      case nil: continue
      }
    }
  }

  private enum Tool { case page, screenshot, send }

  private static func tool(_ name: String) -> Tool? {
    if name == "SendUserFile" { return .send }
    guard name.hasPrefix("mcp__") else { return nil }
    let action = name.split(separator: "__").last.map { $0.lowercased() } ?? ""
    if action.contains("screenshot") { return .screenshot }
    if action.contains("navigate") || action.hasSuffix("new_page")
      || ["preview_start", "tabs_create", "create_tab", "open_url"].contains(action)
    {
      return .page
    }
    return nil
  }

  private static func image(_ path: String) -> Bool {
    ["png", "jpg", "jpeg", "webp"].contains((path as NSString).pathExtension.lowercased())
  }

  /// A worktree belongs to the repository that holds it.
  private static func project(_ cwd: String) -> String {
    let parts = cwd.split(separator: "/").map(String.init)
    if let index = parts.firstIndex(where: { $0 == ".claude" || $0 == ".worktrees" }), index > 0 {
      return parts[index - 1]
    }
    return parts.last ?? cwd
  }
}

extension Workload {
  /// The newest page an agent opened on this listener. A visit from before the listening process
  /// started belongs to whatever held the port then.
  public func agentVisit(_ visits: [AgentVisit], port: Int) -> AgentVisit? {
    let pids = Set(listeners.filter { $0.port == port && $0.transport == .tcp }.map(\.pid))
    guard let start = members.filter({ pids.contains($0.identity.pid) }).map(\.identity.start).min()
    else { return nil }
    let started = Date(timeIntervalSince1970: Double(start) / 1e6)
    return visits.first { visit in
      let parts = URLComponents(url: visit.url, resolvingAgainstBaseURL: false)
      let root =
        ["", "/"].contains(parts?.path ?? "") && parts?.query == nil && parts?.fragment == nil
      return visit.url.port == port && visit.date >= started && !root && servesRoute(visit.url)
    }
  }
}
