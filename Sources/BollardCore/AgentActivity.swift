import Darwin
import Foundation

/// A loopback page a coding agent opened in a browser tool or script.
public struct AgentVisit: Sendable, Hashable {
  public let url: URL
  public let date: Date
  public let project: String
  public let agent: String
}

/// The image a coding agent meant the user to see, or its latest visual check.
public struct AgentShot: Sendable, Hashable, Identifiable {
  public let url: URL
  public let date: Date
  public let project: String
  public let agent: String
  /// Sent to the user on purpose, rather than the session's latest check.
  public let sent: Bool
  /// Other screenshots from the same session that are left out as intermediate checks.
  public let hidden: Int
  /// Copied from the transcript rather than saved by the agent, so its file name means nothing.
  public let inline: Bool
  public var id: String { "agent-shot:" + url.path }
}

/// Reads what Claude Code and Codex agents looked at from their local transcripts, so a preview
/// needs no share step. Only tool calls, the code and commands they ran, and image links in agent
/// replies are decoded, for loopback URLs and image paths. An image an agent received inline is
/// copied to a private cache only when it is the one shown. Other conversation text is skipped.
public struct AgentActivity: Sendable {
  public private(set) var visits: [AgentVisit] = []
  public private(set) var shots: [AgentShot] = []
  private var transcripts: [String: Transcript] = [:]

  private static let lifetime: TimeInterval = 86_400
  private static let firstRead: Int64 = 8 * 1_048_576
  private static let chunk = 32 * 1_048_576
  private static let parseLimit = 256 * 1024

  public init() {}

  public enum Source: Sendable { case claude, codex }

  private enum Check: Sendable, Hashable {
    case file(String)
    /// A transcript line holding the image as tool output.
    case inline(offset: Int64, length: Int)
  }

  private struct Transcript: Sendable {
    let source: Source
    var device: dev_t
    var inode: ino_t
    var offset: Int64
    var skipping: Bool
    var subagent = false
    var project = ""
    var visits: [AgentVisit] = []
    var checks: [(check: Check, date: Date)] = []
    var sent: [(path: String, date: Date)] = []
    /// Claude tool-use IDs, so an inline result can be traced to the tool that produced it.
    var tools: [String: (name: String, date: Date)] = [:]
    var agent: String { source == .claude ? "Claude Code" : "Codex" }
  }

  public static var defaultCache: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/Bollard/AgentShots", isDirectory: true)
  }

  public mutating func update(
    claude: URL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".claude/projects", isDirectory: true),
    codex: URL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".codex/sessions", isDirectory: true),
    cache: URL = defaultCache, now: Date = Date()
  ) {
    var next: [String: Transcript] = [:]
    let files =
      Self.recent(Self.claudeFiles(claude), now: now).map { ($0, Source.claude) }
      + Self.recent(Self.codexFiles(codex), now: now).map { ($0, Source.codex) }
    for (file, source) in files {
      let size = Int64(file.info.st_size)
      var state = transcripts[file.url.path]
      if state?.device != file.info.st_dev || state?.inode != file.info.st_ino
        || (state?.offset ?? 0) > size
      {
        state = nil
      }
      let start = max(0, size - Self.firstRead)
      var current =
        state
        ?? Transcript(
          source: source, device: file.info.st_dev, inode: file.info.st_ino, offset: start,
          skipping: start > 0)
      Self.read(file.url, into: &current, size: size, now: now)
      next[file.url.path] = current
    }
    transcripts = next
    summarize(now: now, cache: cache)
  }

  // MARK: Choosing what to show

  private mutating func summarize(now: Date, cache: URL) {
    func fresh(_ date: Date) -> Bool { (0..<Self.lifetime).contains(now.timeIntervalSince(date)) }
    let live = transcripts.filter { !$0.value.subagent }
    var seen = Set<URL>()
    visits = live.values.flatMap(\.visits).filter { fresh($0.date) }
      .sorted { $0.date > $1.date }.filter { seen.insert($0.url).inserted }
    Self.prune(cache, now: now)
    var paths = Set<String>()
    var result: [AgentShot] = []
    for (path, t) in live {
      let checks = t.checks.filter { fresh($0.date) }
      var chosen: [(url: URL, date: Date, sent: Bool, inline: Bool)] = []
      for item in t.sent.reversed() where fresh(item.date) && chosen.count < 6 {
        if let url = Self.available(item.path) { chosen.append((url, item.date, true, false)) }
      }
      // What the agent sent is what it meant the user to see. Otherwise its newest check that can
      // still be shown stands in for the result, and earlier checks only count as hidden.
      var shownCheck: Check?
      for item in checks.reversed().prefix(8) {
        let url: URL? =
          switch item.check {
          case .file(let file): Self.available(file)
          case .inline(let offset, let length):
            Self.materialize(path, t, offset: offset, length: length, cache: cache)
          }
        guard let url else { continue }
        shownCheck = item.check
        if !chosen.contains(where: { $0.url == url }) {
          let inline = if case .inline = item.check { true } else { false }
          chosen.append((url, item.date, false, inline))
        }
        break
      }
      var distinct = Set(checks.map(\.check))
      if let shownCheck { distinct.remove(shownCheck) }
      for file in chosen where file.sent { distinct.remove(.file(file.url.path)) }
      for file in chosen where paths.insert(file.url.path).inserted {
        result.append(
          AgentShot(
            url: file.url, date: file.date, project: t.project, agent: t.agent, sent: file.sent,
            hidden: distinct.count, inline: file.inline))
      }
    }
    shots = result.sorted { $0.date == $1.date ? $0.url.path < $1.url.path : $0.date > $1.date }
  }

  private static func available(_ path: String) -> URL? {
    var info = stat()
    guard lstat(path, &info) == 0, info.st_uid == getuid() else { return nil }
    return PreviewShelf.image(at: path)
  }

  /// Copies one inline image out of a transcript line into the private cache.
  private static func materialize(
    _ path: String, _ t: Transcript, offset: Int64, length: Int, cache: URL
  ) -> URL? {
    let stem = cache.appendingPathComponent("\(t.device)-\(t.inode)-\(offset)").path
    for ext in ["png", "jpg", "webp"] {
      if let url = available(stem + "." + ext) { return url }
    }
    guard length <= chunk, let line = pread(path, offset: offset, length: length),
      let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      let (data, ext) = lastImage(t.source == .claude ? row["message"] : row["payload"]),
      privateFolder(cache)
    else { return nil }
    let url = URL(fileURLWithPath: stem + "." + ext)
    guard (try? data.write(to: url, options: .atomic)) != nil
    else { return available(url.path) }
    chmod(url.path, 0o600)
    return available(url.path)
  }

  private static func lastImage(_ value: Any?) -> (Data, String)? {
    var found: (String, String)?
    func walk(_ value: Any?) {
      if let list = value as? [Any] {
        list.forEach(walk)
      } else if let object = value as? [String: Any] {
        if let source = object["source"] as? [String: Any], source["type"] as? String == "base64",
          let data = source["data"] as? String, let type = source["media_type"] as? String
        {
          found = (data, type)
        } else if object["type"] as? String == "input_image",
          let link = object["image_url"] as? String, link.hasPrefix("data:"),
          let comma = link.firstIndex(of: ",")
        {
          let type = link.dropFirst(5).prefix { $0 != ";" && $0 != "," }
          found = (String(link[link.index(after: comma)...]), String(type))
        } else {
          for key in object.keys.sorted() { walk(object[key]) }
        }
      }
    }
    walk(value)
    let types = ["image/png": "png", "image/jpeg": "jpg", "image/webp": "webp"]
    guard let (text, type) = found, let ext = types[type],
      let data = Data(base64Encoded: text), data.count <= 64 * 1_048_576
    else { return nil }
    return (data, ext)
  }

  private static func privateFolder(_ url: URL) -> Bool {
    try? FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var info = stat()
    return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
      && info.st_uid == getuid() && info.st_mode & 0o077 == 0
  }

  private static func prune(_ cache: URL, now: Date) {
    guard
      let files = try? FileManager.default.contentsOfDirectory(
        at: cache, includingPropertiesForKeys: [.contentModificationDateKey])
    else { return }
    let dated = files.map { url in
      (
        url,
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
          .contentModificationDate ?? .distantPast
      )
    }.sorted { $0.1 > $1.1 }
    for (index, (url, date)) in dated.enumerated()
    where index >= 64 || now.timeIntervalSince(date) >= lifetime {
      try? FileManager.default.removeItem(at: url)
    }
  }

  // MARK: Finding transcripts

  private static func claudeFiles(_ root: URL) -> [URL] {
    // Subagent transcripts live one level deeper and are intermediate work by design.
    children(root).prefix(512).flatMap { children($0).filter { $0.pathExtension == "jsonl" } }
  }

  private static func codexFiles(_ root: URL) -> [URL] {
    // Sessions are filed in year, month and day folders. The newest three days cover a day's work.
    func newest(_ urls: [URL], _ count: Int) -> [URL] {
      Array(urls.sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(count))
    }
    let months = newest(children(root), 2).flatMap { newest(children($0), 2) }
    let days = newest(months.flatMap { children($0) }, 3)
    return days.flatMap { children($0).filter { $0.pathExtension == "jsonl" } }
  }

  private static func children(_ url: URL) -> [URL] {
    let found = try? FileManager.default.contentsOfDirectory(
      at: url, includingPropertiesForKeys: nil)
    return Array((found ?? []).prefix(4096))
  }

  private static func recent(_ files: [URL], now: Date) -> [(url: URL, info: stat)] {
    var found: [(url: URL, info: stat)] = []
    for url in files.prefix(4096) {
      var info = stat()
      guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        info.st_uid == getuid(), info.st_size > 0,
        now.timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) < lifetime
      else { continue }
      found.append((url, info))
    }
    return Array(
      found.sorted { $0.info.st_mtimespec.tv_sec > $1.info.st_mtimespec.tv_sec }.prefix(12))
  }

  // MARK: Reading

  private static func pread(_ path: String, offset: Int64, length: Int) -> Data? {
    let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var data = Data(count: length)
    let count = data.withUnsafeMutableBytes { Darwin.pread(fd, $0.baseAddress, length, offset) }
    return count == length ? data : nil
  }

  private static func read(_ url: URL, into t: inout Transcript, size: Int64, now: Date) {
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_dev == t.device, info.st_ino == t.inode,
      info.st_mode & S_IFMT == S_IFREG
    else { return }
    var budget = 4
    reading: while t.offset < size, budget > 0 {
      budget -= 1
      let length = Int(min(size - t.offset, Int64(chunk)))
      var data = Data(count: length)
      let count = data.withUnsafeMutableBytes {
        Darwin.pread(fd, $0.baseAddress, length, off_t(t.offset))
      }
      guard count > 0 else { break }
      if count < length { data.removeLast(length - count) }
      var start = 0
      if t.skipping {
        // Finish skipping a line that began before this read, or one too long to keep.
        guard let newline = newline(in: data[...]) else {
          t.offset += Int64(count)
          continue
        }
        start = newline + 1
        t.skipping = false
      }
      guard let end = data[start...].lastIndex(of: 10) else {
        if count == chunk {
          t.skipping = true
          t.offset += Int64(count)
          continue
        }
        // A partial line at the end of the file. Wait for the writer to finish it.
        t.offset += Int64(start)
        break reading
      }
      var lineStart = start
      while lineStart < end {
        let lineEnd = newline(in: data[lineStart..<end]) ?? end
        if lineEnd > lineStart {
          // Decoded lines are autoreleased, and one update can decode over 100 MB of them.
          autoreleasepool {
            record(data[lineStart..<lineEnd], at: t.offset + Int64(lineStart), into: &t)
          }
        }
        lineStart = lineEnd + 1
      }
      t.offset += Int64(end + 1)
    }
    t.visits = Array(t.visits.suffix(64))
    t.checks = Array(t.checks.suffix(64))
    t.sent = Array(t.sent.suffix(24))
    if t.tools.count > 512 {
      t.tools = t.tools.filter { now.timeIntervalSince($0.value.date) < lifetime }
    }
  }

  /// Transcripts run to megabytes, where Data's own searches cost more than the rest of a read.
  private static func newline(in data: Data) -> Data.Index? {
    data.withUnsafeBytes { bytes in
      guard let base = bytes.baseAddress, let hit = memchr(base, 10, bytes.count) else {
        return nil
      }
      return data.startIndex + base.distance(to: UnsafeRawPointer(hit))
    }
  }
  private static func find(_ needle: Data, in data: Data) -> Range<Data.Index>? {
    data.withUnsafeBytes { bytes in
      needle.withUnsafeBytes { key in
        guard let base = bytes.baseAddress, let start = key.baseAddress,
          let hit = memmem(base, bytes.count, start, key.count)
        else { return nil }
        let index = data.startIndex + base.distance(to: UnsafeRawPointer(hit))
        return index..<(index + key.count)
      }
    }
  }

  private static let assistant = Data(#""assistant""#.utf8)
  /// The only Codex rows worth decoding.
  private static let codexRows = [
    "session_meta", "turn_context", "custom_tool_call", "function_call", "assistant",
  ].map { Data("\"\($0)\"".utf8) }
  private static let toolResult = Data(#""tool_result""#.utf8)
  private static let imageBlock = Data(#""type":"image""#.utf8)
  private static let toolUseID = Data(#""tool_use_id":""#.utf8)
  private static let sidechain = Data(#""isSidechain":true"#.utf8)
  private static let inputImage = Data(#""input_image""#.utf8)
  private static let callOutput = Data(#"_call_output""#.utf8)
  private static let stamps = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

  private static func record(_ line: Data, at offset: Int64, into t: inout Transcript) {
    if t.subagent { return }
    switch t.source {
    case .claude:
      if find(toolResult, in: line) != nil, find(imageBlock, in: line) != nil {
        inlineClaude(line, at: offset, into: &t)
      } else if line.count <= parseLimit, find(assistant, in: line) != nil {
        claude(line, into: &t)
      }
    case .codex:
      if find(inputImage, in: line) != nil, find(callOutput, in: line) != nil {
        // Codex writes the timestamp first. Reading it there avoids decoding the image.
        let head = String(decoding: line.prefix(80), as: UTF8.self)
        if let start = head.range(of: #""timestamp":""#)?.upperBound,
          let end = head[start...].firstIndex(of: "\""),
          let date = try? stamps.parse(String(head[start..<end]))
        {
          t.checks.append((.inline(offset: offset, length: line.count), date))
        }
      } else if line.count <= parseLimit,
        codexRows.contains(where: { find($0, in: line) != nil })
      {
        codex(line, into: &t)
      }
    }
  }

  private static func inlineClaude(_ line: Data, at offset: Int64, into t: inout Transcript) {
    guard find(sidechain, in: line.prefix(512)) == nil, let marker = find(toolUseID, in: line)
    else { return }
    let id = String(
      decoding: line[marker.upperBound...].prefix(128).prefix { $0 != 34 }, as: UTF8.self)
    // An image read from disk is already known by its path. Desktop captures of other apps are
    // not previews.
    guard let tool = t.tools[id], tool.name != "Read", !tool.name.hasPrefix("mcp__computer-use__")
    else { return }
    t.checks.append((.inline(offset: offset, length: line.count), tool.date))
  }

  private static func claude(_ line: Data, into t: inout Transcript) {
    guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      row["type"] as? String == "assistant", row["isSidechain"] as? Bool != true,
      let stamp = row["timestamp"] as? String, let date = try? stamps.parse(stamp),
      let message = row["message"] as? [String: Any],
      let blocks = message["content"] as? [[String: Any]]
    else { return }
    let cwd = (row["cwd"] as? String).flatMap { $0.hasPrefix("/") ? $0 : nil }
    if let cwd { t.project = project(cwd) }
    for block in blocks {
      if block["type"] as? String == "text", let text = block["text"] as? String {
        for path in imageLinks(text, cwd: cwd) { send(path, date, &t) }
        continue
      }
      guard block["type"] as? String == "tool_use", let name = block["name"] as? String,
        let input = block["input"] as? [String: Any]
      else { continue }
      if let id = block["id"] as? String { t.tools[id] = (name, date) }
      tool(name, input, date: date, cwd: cwd, into: &t)
    }
  }

  private static func tool(
    _ name: String, _ input: [String: Any], date: Date, cwd: String?, into t: inout Transcript
  ) {
    switch name {
    case "SendUserFile":
      for file in input["files"] as? [String] ?? [] {
        if let path = absolute(file, cwd: cwd) { send(path, date, &t) }
      }
    case "Read":
      if let file = input["file_path"] as? String, let path = absolute(file, cwd: cwd) {
        t.checks.append((.file(path), date))
      }
    case "Bash":
      if let command = input["command"] as? String { script(command, date: date, into: &t) }
    default:
      guard name.hasPrefix("mcp__"), !name.hasPrefix("mcp__computer-use__") else { return }
      if let steps = input["actions"] as? [[String: Any]] {
        for step in steps.prefix(64) {
          if let inner = step["name"] as? String, let args = step["input"] as? [String: Any] {
            tool("mcp__batch__" + inner, args, date: date, cwd: cwd, into: &t)
          }
        }
        return
      }
      let action = name.split(separator: "__").last.map { $0.lowercased() } ?? ""
      if action.contains("navigate") || action.hasSuffix("new_page")
        || ["preview_start", "tabs_create", "create_tab", "open_url"].contains(action),
        let text = input["url"] as? String
      {
        visit(text, date, &t)
      }
      if action.contains("screenshot") {
        for key in ["filePath", "filename", "savePath", "path"] {
          if let file = input[key] as? String, file.hasPrefix("/"),
            let path = absolute(file, cwd: nil)
          {
            t.checks.append((.file(path), date))
            break
          }
        }
      }
    }
  }

  private static func codex(_ line: Data, into t: inout Transcript) {
    guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      let payload = row["payload"] as? [String: Any]
    else { return }
    switch row["type"] as? String {
    case "session_meta":
      if let source = payload["source"] as? [String: Any], source["subagent"] != nil {
        t.subagent = true
      }
      if let cwd = payload["cwd"] as? String, cwd.hasPrefix("/") { t.project = project(cwd) }
    case "turn_context":
      if let cwd = payload["cwd"] as? String, cwd.hasPrefix("/") { t.project = project(cwd) }
    case "response_item":
      guard let stamp = row["timestamp"] as? String, let date = try? stamps.parse(stamp) else {
        return
      }
      switch payload["type"] as? String {
      case "custom_tool_call", "function_call":
        if let code = (payload["input"] ?? payload["arguments"]) as? String {
          script(code, date: date, into: &t)
        }
      case "message" where payload["role"] as? String == "assistant":
        for block in payload["content"] as? [[String: Any]] ?? [] {
          if let text = block["text"] as? String {
            for path in imageLinks(text, cwd: nil) { send(path, date, &t) }
          }
        }
      default: return
      }
    default: return
    }
  }

  // MARK: Patterns

  private static let loopback =
    #"https?://(?:localhost|127(?:\.\d{1,3}){3}|\[::1\])(?::\d+)?[^\s'"`<>\\]*"#
  private static let gotoPattern = try! NSRegularExpression(
    pattern: #"(?:goto|navigate\w*|new_?page|newPage|open_url)\s*\(\s*\{?\s*(?:url\s*:\s*)?['"`]("#
      + loopback + #")['"`]"#)
  private static let shotPattern = try! NSRegularExpression(
    pattern:
      #"(?:screenshot|view_image)\s*\(\s*\{[^}]{0,400}?path\s*:\s*['"`](/[^'"`\n]+?\.(?:png|jpe?g|webp))['"`]"#,
    options: [.caseInsensitive])
  private static let imagePattern = try! NSRegularExpression(
    pattern: #"!\[[^\]\n]{0,300}\]\(<?((?:file://)?/[^)\s>]+?\.(?:png|jpe?g|webp))>?\)"#,
    options: [.caseInsensitive])

  private static func matches(_ pattern: NSRegularExpression, _ text: String) -> [String] {
    let range = NSRange(text.startIndex..., in: text)
    return pattern.matches(in: text, range: range).compactMap { match in
      Range(match.range(at: 1), in: text).map { String(text[$0]) }
    }
  }

  /// A command or code cell that drives a headless browser: its page loads and screenshot files.
  private static func script(_ code: String, date: Date, into t: inout Transcript) {
    guard code.utf8.count <= parseLimit else { return }
    for url in matches(gotoPattern, code) where !url.contains("${") { visit(url, date, &t) }
    for file in matches(shotPattern, code) where !file.contains("${") {
      if let path = absolute(file, cwd: nil) { t.checks.append((.file(path), date)) }
    }
  }

  private static func imageLinks(_ text: String, cwd: String?) -> [String] {
    guard text.contains("![") else { return [] }
    return matches(imagePattern, text).compactMap { link in
      let path = link.hasPrefix("file://") ? String(link.dropFirst(7)) : link
      return absolute(path.removingPercentEncoding ?? path, cwd: cwd)
    }
  }

  private static func visit(_ text: String, _ date: Date, _ t: inout Transcript) {
    guard text.lowercased().hasPrefix("http"), let url = PreviewShelf.localRoute(text) else {
      return
    }
    t.visits.removeAll { $0.url == url }
    t.visits.append(AgentVisit(url: url, date: date, project: t.project, agent: t.agent))
  }

  private static func send(_ path: String, _ date: Date, _ t: inout Transcript) {
    t.sent.removeAll { $0.path == path }
    t.sent.append((path, date))
  }

  private static func absolute(_ file: String, cwd: String?) -> String? {
    let path = file.hasPrefix("/") ? file : cwd.map { $0 + "/" + file } ?? ""
    let clean = (path as NSString).standardizingPath
    let ext = (clean as NSString).pathExtension.lowercased()
    return clean.hasPrefix("/") && ["png", "jpg", "jpeg", "webp"].contains(ext) ? clean : nil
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
    guard
      let start = members.filter({ pids.contains($0.identity.pid) }).map(\.identity.start).min()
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
