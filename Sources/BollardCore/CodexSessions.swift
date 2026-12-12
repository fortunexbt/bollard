import Foundation
import ProcessBridge
import SQLite3

public struct CodexSession: Identifiable, Hashable, Sendable {
  public enum Status: String, Sendable, Hashable {
    case running, completed, failed, interrupted, archived, unknown
  }

  public let id: UUID
  /// A tagged job can remain after Codex releases its writer. Never assign a host by folder.
  public let host: Identity?
  public let parent: UUID?
  public let name: String
  public let role: String?
  public let directory: String
  public let status: Status
  public let archived: Bool
  public let updated: Date?
  package let turnOrdinal: Int64?

  public init(
    id: UUID, host: Identity?, parent: UUID? = nil, name: String, role: String? = nil,
    directory: String, status: Status = .unknown, archived: Bool = false, updated: Date? = nil,
    turnOrdinal: Int64? = nil
  ) {
    self.id = id
    self.host = host
    self.parent = parent
    self.name = name
    self.role = role
    self.directory = directory
    self.status = status
    self.archived = archived
    self.updated = updated
    self.turnOrdinal = turnOrdinal
  }
}

public enum CodexSessions {
  /// Only open writer descriptors establish a host association. Old files persist after a turn.
  public static func read(
    hosts: [Identity], jobs: Set<UUID> = [],
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> [CodexSession] {
    guard !hosts.isEmpty || !jobs.isEmpty, home.isFileURL, !Task.isCancelled else { return [] }
    guard let resolved = realpath(home.path, nil) else { return [] }
    defer { free(resolved) }
    let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    var locks = [DPCodexLock](repeating: DPCodexLock(), count: 256)
    var owners: [UUID: Identity] = [:]
    var ambiguous = Set<UUID>()
    for host in hosts.prefix(8) {
      let count = dp_codex_locks(
        host.pid, host.start, host.unique, host.version, base.path, &locks, Int32(locks.count))
      for lock in locks.prefix(Int(count)) {
        let id = UUID(uuid: lock.bytes)
        if let prior = owners[id], prior != host { ambiguous.insert(id) } else { owners[id] = host }
      }
    }
    guard !owners.isEmpty || !jobs.isEmpty, !Task.isCancelled else { return [] }
    let index = SessionIndex(base.appendingPathComponent(".codex", isDirectory: true))
    var sessions: [CodexSession] = []
    let ids = Set(owners.keys).union(jobs.sorted { $0.uuidString < $1.uuidString }.prefix(256))
    for id in ids where !ambiguous.contains(id) {
      if Task.isCancelled { return [] }
      if let row = index.session(id, host: owners[id]) { sessions.append(row) }
    }
    return sessions.sorted {
      if $0.updated != $1.updated {
        return ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast)
      }
      return $0.id.uuidString < $1.id.uuidString
    }
  }
}

private final class SessionIndex {
  private let state: OpaquePointer?
  private let history: OpaquePointer?
  private let thread: OpaquePointer?
  private let edge: OpaquePointer?
  private let turn: OpaquePointer?

  init(_ directory: URL) {
    state = SessionMetadata.database(directory.appendingPathComponent("state_5.sqlite"))
    history = SessionMetadata.database(directory.appendingPathComponent("thread_history_1.sqlite"))
    thread = SessionMetadata.lookup(
      state,
      """
      SELECT name, agent_nickname, agent_role, cwd, updated_at, archived
      FROM threads WHERE id = ?1 LIMIT 1
      """)
    edge = SessionMetadata.lookup(
      state,
      """
      SELECT parent_thread_id FROM thread_spawn_edges WHERE child_thread_id = ?1 LIMIT 1
      """)
    turn = SessionMetadata.lookup(
      history,
      """
      SELECT status, started_at, completed_at, rollout_ordinal FROM thread_turns
      WHERE thread_id = ?1 ORDER BY rollout_ordinal DESC LIMIT 1
      """)
  }

  deinit {
    for statement in [thread, edge, turn] { sqlite3_finalize(statement) }
    sqlite3_close(state)
    sqlite3_close(history)
  }

  private func date(_ statement: OpaquePointer, _ column: Int32) -> Date? {
    guard sqlite3_column_type(statement, column) == SQLITE_INTEGER else { return nil }
    let seconds = sqlite3_column_int64(statement, column)
    guard seconds > 0, seconds < 253_402_300_800 else { return nil }
    return Date(timeIntervalSince1970: Double(seconds))
  }

  func session(_ id: UUID, host: Identity?) -> CodexSession? {
    let key = id.uuidString.lowercased()
    var parent: UUID?
    var name: String?
    var role: String?
    var directory = ""
    var updated: Date?
    var status = CodexSession.Status.unknown
    var ordinal: Int64?
    var archived = false
    var indexed = false
    SessionMetadata.row(thread, key) { statement in
      indexed = true
      name = SessionMetadata.label(statement, 0) ?? SessionMetadata.label(statement, 1)
      role = SessionMetadata.label(statement, 2)
      if let cwd = SessionMetadata.text(statement, 3), cwd.hasPrefix("/") { directory = cwd }
      updated = date(statement, 4)
      archived = sqlite3_column_int(statement, 5) == 1
    }
    guard host != nil || indexed else { return nil }
    SessionMetadata.row(edge, key) { statement in
      if let value = SessionMetadata.text(statement, 0), let uuid = UUID(uuidString: value),
        uuid != id
      {
        parent = uuid
      }
    }
    SessionMetadata.row(turn, key) { statement in
      if sqlite3_column_type(statement, 3) == SQLITE_INTEGER {
        ordinal = sqlite3_column_int64(statement, 3)
      }
      switch SessionMetadata.text(statement, 0) {
      case "inProgress": status = host == nil ? .unknown : .running
      case "completed": status = .completed
      case "failed": status = .failed
      case "interrupted": status = .interrupted
      default: status = .unknown
      }
      if let ended = date(statement, 2), status != .running {
        updated = ended
      } else if let start = date(statement, 1) {
        updated = start
      }
    }
    let folder = (directory as NSString).lastPathComponent
    let fallback = (folder.isEmpty || folder == "/" ? "Codex" : folder) + " · " + key.suffix(6)
    return CodexSession(
      id: id, host: host, parent: parent, name: name ?? fallback,
      role: role, directory: directory, status: archived && status == .unknown ? .archived : status,
      archived: archived, updated: updated, turnOrdinal: ordinal)
  }
}
