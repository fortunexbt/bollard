import BollardCore
import Foundation
import ProcessBridge
import SQLite3

func codexChecks() throws {
  let fm = FileManager.default
  let home = fm.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("bollard-codex-\(UUID().uuidString)", isDirectory: true)
  let base = home.appendingPathComponent(".codex", isDirectory: true)
  let locks = base.appendingPathComponent("thread-writer-locks", isDirectory: true)
  try fm.createDirectory(at: locks, withIntermediateDirectories: true)
  var files: [FileHandle] = []
  defer {
    for file in files { try? file.close() }
    try? fm.removeItem(at: home)
  }
  func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw SafetyError("Codex checks: \(message)") }
  }
  func database(_ name: String) throws -> OpaquePointer {
    var db: OpaquePointer?
    guard sqlite3_open(base.appendingPathComponent(name).path, &db) == SQLITE_OK, let db else {
      sqlite3_close(db)
      throw SafetyError("Cannot create Codex metadata fixture.")
    }
    return db
  }
  func execute(_ db: OpaquePointer, _ sql: String) throws {
    try check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "fixture statement")
  }
  func hold(_ file: URL) throws {
    try Data().write(to: file)
    files.append(try FileHandle(forReadingFrom: file))
  }

  var raw = DPIdentity()
  let pid = getpid()
  guard dp_identity(pid, &raw) != 0, let entry = try Native.table().first(where: { $0.pid == pid })
  else { throw SafetyError("Missing test process identity.") }
  let host = Identity(pid: pid, start: entry.start, unique: raw.unique, version: raw.version)
  let ids = (0..<7).map { _ in UUID() }
  let keys = ids.map { $0.uuidString.lowercased() }
  let paths = keys.map { locks.appendingPathComponent($0 + ".lock") }
  for path in paths.prefix(6) { try hold(path) }
  files.append(try FileHandle(forReadingFrom: paths[0]))
  try Data().write(to: paths[6])
  try hold(base.appendingPathComponent(keys[6] + ".lock"))
  try hold(locks.appendingPathComponent(keys[6] + ".lock.old"))
  try hold(locks.appendingPathComponent(String(repeating: "g", count: 36) + ".lock"))

  func read() -> [CodexSession] { CodexSessions.read(hosts: [host], home: home) }
  let initial = read()
  try check(
    initial.count == 6 && Set(initial.map(\.id)) == Set(ids.prefix(6)),
    "only distinct UUID locks held under the exact directory count")
  try check(
    initial.allSatisfy { $0.host == host && $0.status == .unknown && $0.updated == nil },
    "a missing database leaves the verified hosts intact")
  try check(
    !fm.fileExists(atPath: base.appendingPathComponent("state_5.sqlite").path),
    "discovery cannot create databases")
  let wrong = [
    Identity(pid: pid, start: host.start + 1, unique: host.unique, version: host.version),
    Identity(pid: pid, start: host.start, unique: host.unique + 1, version: host.version),
    Identity(pid: pid, start: host.start, unique: host.unique, version: host.version + 1),
  ]
  try check(
    CodexSessions.read(hosts: wrong, home: home).isEmpty,
    "a changed process identity cannot inherit sessions")

  let state = try database("state_5.sqlite")
  defer { sqlite3_close(state) }
  let history = try database("thread_history_1.sqlite")
  defer { sqlite3_close(history) }
  try execute(
    state,
    """
    CREATE TABLE threads(id TEXT PRIMARY KEY, name TEXT, agent_nickname TEXT, agent_role TEXT,
      cwd TEXT, updated_at INTEGER, archived INTEGER);
    CREATE TABLE thread_spawn_edges(child_thread_id TEXT PRIMARY KEY, parent_thread_id TEXT);
    INSERT INTO threads VALUES
      ('\(keys[0])', 'Atlas overview', NULL, NULL, '/work/Atlas', 120, 0),
      ('\(keys[1])', NULL, 'Rook', 'explorer', '/work/Atlas', 200, 0),
      ('\(keys[2])', '', NULL, NULL, '/work/Harbor', 300, 0),
      ('\(keys[3])', 'Paused', NULL, NULL, '/work/Atlas', 400, 0),
      ('\(keys[4])', 'Old', NULL, NULL, '/work/Atlas', 500, 1),
      ('\(keys[6])', 'Closed', NULL, NULL, '/work/Atlas', 600, 0);
    INSERT INTO thread_spawn_edges VALUES ('\(keys[1])', '\(keys[0])');
    """)
  try execute(
    history,
    """
    CREATE TABLE thread_turns(thread_id TEXT, rollout_ordinal INTEGER, status TEXT,
      started_at INTEGER, completed_at INTEGER);
    CREATE UNIQUE INDEX turn_page ON thread_turns(thread_id, rollout_ordinal);
    INSERT INTO thread_turns VALUES
      ('\(keys[0])', 2, 'inProgress', 110, NULL),
      ('\(keys[0])', 1, 'failed', 80, 90),
      ('\(keys[1])', 1, 'completed', 110, 150),
      ('\(keys[2])', 1, 'failed', 200, 260),
      ('\(keys[3])', 1, 'interrupted', 350, 370),
      ('\(keys[4])', 1, 'completed', 410, 450),
      ('\(keys[5])', 1, 'futureKind', 520, NULL);
    """)
  let rows = read()
  let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
  try check(rows.count == 6 && byID[ids[6]] == nil, "metadata cannot resurrect a closed thread")
  try check(
    byID[ids[0]]?.name == "Atlas overview" && byID[ids[0]]?.status == .running
      && byID[ids[0]]?.updated == Date(timeIntervalSince1970: 110)
      && byID[ids[0]]?.turnOrdinal == 2,
    "latest turn by ordinal, independent of title edits")
  try check(
    byID[ids[1]]?.parent == ids[0] && byID[ids[1]]?.name == "Rook"
      && byID[ids[1]]?.role == "explorer" && byID[ids[1]]?.directory == "/work/Atlas"
      && byID[ids[1]]?.status == .completed
      && byID[ids[1]]?.updated == Date(timeIntervalSince1970: 150),
    "child metadata and completion time take precedence")
  try check(
    byID[ids[2]]?.name.hasPrefix("Harbor") == true && byID[ids[2]]?.status == .failed
      && byID[ids[3]]?.status == .interrupted && byID[ids[4]]?.archived == true
      && byID[ids[4]]?.status == .completed
      && byID[ids[5]]?.status == .unknown, "folder fallback and conservative status mapping")
  try check(rows == read(), "stable results")
  let retained = CodexSessions.read(hosts: [], jobs: [ids[0], ids[1], UUID()], home: home)
  try check(
    retained.count == 2 && retained.allSatisfy { $0.host == nil }
      && retained.first { $0.id == ids[1] }?.status == .completed
      && retained.first { $0.id == ids[0] }?.status == .unknown,
    "jobs can recover indexed metadata without inventing a host or reviving an old turn")
  let together = CodexSessions.read(hosts: [host], jobs: [ids[0], ids[1]], home: home)
  try check(together == rows, "a live writer and multiple jobs still describe one conversation")
  try execute(history, "BEGIN EXCLUSIVE")
  try check(read().first { $0.id == ids[0] }?.status == .unknown, "busy history does not block")
  try execute(history, "ROLLBACK; DROP INDEX turn_page;")
  let unindexed = read().first { $0.id == ids[0] }
  try check(
    unindexed?.status == .unknown && unindexed?.name == "Atlas overview",
    "never scan an unindexed turns table")
  try execute(
    state, "DROP TABLE thread_spawn_edges; ALTER TABLE threads RENAME COLUMN name TO old_name;")
  try check(read().allSatisfy { $0.parent == nil && $0.updated == nil }, "ignore schema drift")
  try files[1].close()
  try check(!read().contains { $0.id == ids[1] }, "a released descriptor disappears immediately")
}
