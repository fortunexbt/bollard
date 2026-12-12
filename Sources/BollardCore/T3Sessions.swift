import Foundation
import SQLite3

/// A launch marker can survive the shell. It is context for inspection only.
public struct T3Thread: Hashable, Sendable, Identifiable {
  public enum RunStatus: String, Hashable, Sendable {
    case preparing, queued, starting, running, waiting, completed, interrupted, failed, cancelled
    case rolledBack = "rolled_back"

    fileprivate var label: String {
      switch self {
      case .preparing: "Preparing"
      case .queued: "Queued"
      case .starting: "Starting"
      case .running: "In progress"
      case .waiting: "Waiting"
      case .completed: "Completed"
      case .interrupted: "Interrupted"
      case .failed: "Run failed"
      case .cancelled: "Cancelled"
      case .rolledBack: "Rolled back"
      }
    }
  }

  public enum Settlement: String, Hashable, Sendable {
    case settled, active
  }

  public let id: String
  public let title: String?
  public let provider: String?
  public let lastRun: RunStatus?
  public let settledOverride: Settlement?
  public let archived: Bool
  public let branch: String?
  public let link: URL?
  public fileprivate(set) var terminal: Bool

  /// The latest run can outlive a settlement marker. Neither proves a process is active.
  public var phase: String? {
    if archived {
      guard let lastRun, lastRun != .completed else { return "Archived" }
      return "Archived · " + lastRun.label
    }
    if settledOverride == .settled && (lastRun == nil || lastRun == .completed) { return "Settled" }
    return lastRun?.label
  }

  package init(
    id: String, title: String? = nil, provider: String? = nil,
    lastRun: RunStatus? = nil, settledOverride: Settlement? = nil, archived: Bool = false,
    branch: String? = nil, environment: UUID? = nil, terminal: Bool = false
  ) {
    self.id = id
    self.title = title
    self.provider = provider
    self.lastRun = lastRun
    self.settledOverride = settledOverride
    self.archived = archived
    self.branch = branch
    self.terminal = terminal
    if let environment, Self.valid(id),
      let key = id.addingPercentEncoding(
        withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.")))
    {
      link = URL(string: "t3code://threads/" + environment.uuidString.lowercased() + "/" + key)
    } else {
      link = nil
    }
  }

  static func valid(_ value: String) -> Bool {
    (1...256).contains(value.utf8.count) && value != "." && value != ".."
      && value.utf8.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
          || [37, 45, 46, 58, 95].contains($0)
      }
  }

  public var source: String { terminal ? "T3 terminal" : "T3 Code" }
}

extension Workload {
  /// A shared agent or a mixed tree cannot identify one conversation.
  package var t3Key: String? {
    guard section != .apps && section != .system && !sharedHost else { return nil }
    var key: String?
    for p in members {
      guard let tag = p.t3Thread else { continue }
      if let key, tag != key { return nil }
      key = tag
    }
    return key
  }
}

/// Reads the two small indexed projections, never the event, message or terminal stores.
package struct T3Sessions {
  private var last = Date.distantPast
  private var keys: Set<String> = []
  private var cache: [String: T3Thread] = [:]
  package init() {}

  package mutating func update(
    _ rows: inout [Workload], at now: Date,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) {
    let ids = rows.map(\.t3Key)
    let current = Set(ids.compactMap { $0 })
    guard !current.isEmpty else {
      self = Self()
      return
    }
    if current != keys || !(0..<10).contains(now.timeIntervalSince(last)) {
      cache = Self.read(current, home: home)
      last = now
      keys = current
    }
    for (i, key) in ids.enumerated() {
      guard let key, T3Thread.valid(key) else { continue }
      var thread = cache[key] ?? T3Thread(id: key)
      thread.terminal = rows[i].members.contains { $0.t3Thread == key && $0.t3Terminal }
      rows[i].t3 = thread
    }
  }

  private static func environment(_ file: URL) -> UUID? {
    guard let data = MetadataFile.read(file, maxBytes: 38), data.count >= 36,
      let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines)
    else { return nil }
    return UUID(uuidString: value)
  }

  package static func read(_ ids: Set<String>, home: URL) -> [String: T3Thread] {
    guard !ids.isEmpty, ids.count <= 256, home.isFileURL, !Task.isCancelled else { return [:] }
    guard let resolved = realpath(home.path, nil) else { return [:] }
    defer { free(resolved) }
    let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
      .appendingPathComponent(".t3/userdata", isDirectory: true)
    let file = base.appendingPathComponent("statev2.sqlite")
    guard let db = SessionMetadata.database(file) else { return [:] }
    defer { sqlite3_close(db) }
    let thread = SessionMetadata.lookup(
      db,
      """
      SELECT title, default_provider, json_extract(payload_json, '$.branch'),
        json_extract(payload_json, '$.settledOverride'), archived_at
      FROM orchestration_v2_projection_threads
      WHERE thread_id = ?1 AND deleted_at IS NULL LIMIT 1
      """)
    guard let thread else { return [:] }
    let run = SessionMetadata.lookup(
      db,
      """
      SELECT status FROM orchestration_v2_projection_runs
      WHERE thread_id = ?1 ORDER BY ordinal DESC LIMIT 1
      """)
    defer {
      sqlite3_finalize(thread)
      sqlite3_finalize(run)
    }
    let environment = environment(base.appendingPathComponent("environment-id"))
    var results: [String: T3Thread] = [:]
    for id in ids where T3Thread.valid(id) {
      if Task.isCancelled { return [:] }
      SessionMetadata.row(thread, id) { row in
        let title = SessionMetadata.label(row, 0)
        let provider: String? =
          switch SessionMetadata.text(row, 1) {
          case "codex": "Codex"
          case "claudeAgent": "Claude Code"
          case "opencode": "OpenCode"
          case "gemini": "Gemini"
          default: nil
          }
        let branch = SessionMetadata.label(row, 2)
        let settlement = SessionMetadata.text(row, 3).flatMap(T3Thread.Settlement.init(rawValue:))
        let archived = sqlite3_column_type(row, 4) != SQLITE_NULL
        var lastRun: T3Thread.RunStatus?
        SessionMetadata.row(run, id) { result in
          lastRun = SessionMetadata.text(result, 0).flatMap(T3Thread.RunStatus.init(rawValue:))
        }
        results[id] = T3Thread(
          id: id, title: title, provider: provider, lastRun: lastRun, settledOverride: settlement,
          archived: archived, branch: branch, environment: environment)
      }
    }
    return results
  }
}
