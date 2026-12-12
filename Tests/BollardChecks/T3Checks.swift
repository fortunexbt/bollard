import BollardCore
import Foundation
import ProcessBridge
import SQLite3

func t3Checks() throws {
  let test = PolicyTests()
  let fm = FileManager.default
  let home = fm.temporaryDirectory.appendingPathComponent("Bollard T3 \(UUID())", isDirectory: true)
  let dir = home.appendingPathComponent(".t3/userdata", isDirectory: true)
  try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: home) }
  let file = dir.appendingPathComponent("statev2.sqlite")
  let environment = dir.appendingPathComponent("environment-id")
  let local = UUID()
  let key = "task:parent%3Achild-1"
  let keys: Set<String> = [key, "deleted", "missing"]
  test.check(
    T3Sessions.read(keys, home: home).isEmpty && !fm.fileExists(atPath: file.path),
    "a missing T3 database never creates files")
  try Data((local.uuidString.lowercased() + "\n").utf8).write(to: environment)
  var pointer: OpaquePointer?
  guard sqlite3_open(file.path, &pointer) == SQLITE_OK, let db = pointer else {
    sqlite3_close(pointer)
    throw SafetyError("Could not open private T3 fixture.")
  }
  var closed = false
  defer { if !closed { sqlite3_close(db) } }
  func sql(_ statement: String) throws {
    guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else {
      throw SafetyError("Could not construct private T3 fixture.")
    }
  }
  try sql(
    """
    PRAGMA journal_mode=WAL;
    CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY, title TEXT,
      default_provider TEXT, payload_json TEXT, archived_at TEXT, deleted_at TEXT);
    INSERT INTO orchestration_v2_projection_threads VALUES
      ('\(key)', 'Atlas preview', 'codex', '{"branch":"fix-nav","settledOverride":"settled"}',NULL,NULL),
      ('deleted', 'Removed', 'claudeAgent', '{}', NULL, 'yesterday'),
      ('sleeping', 'No live marker', 'claudeAgent', '{}', NULL, NULL);
    CREATE TABLE orchestration_v2_projection_runs(thread_id TEXT, ordinal INTEGER, status TEXT);
    CREATE INDEX recent ON orchestration_v2_projection_runs(thread_id, ordinal);
    INSERT INTO orchestration_v2_projection_runs VALUES ('\(key)',1,'failed'), ('\(key)',2,'completed');
    """)
  let first = T3Sessions.read(keys, home: home)
  guard first.count == 1, let info = first[key] else {
    throw SafetyError("T3 read failed on indexed WAL fixture.")
  }
  test.check(
    info.title == "Atlas preview" && info.provider == "Codex" && info.branch == "fix-nav"
      && info.phase == "Settled" && info.lastRun == .completed
      && info.settledOverride == .settled && !info.archived,
    "T3 reads only matching live launch markers and the latest run")
  test.check(
    info.link?.absoluteString
      == "t3code://threads/\(local.uuidString.lowercased())/task%3Aparent%253Achild-1",
    "T3 links use their own environment and encode each path component exactly once")
  try sql("INSERT INTO orchestration_v2_projection_runs VALUES ('\(key)',3,'running')")
  let running = T3Sessions.read(keys, home: home)[key]
  test.check(
    running?.phase == "In progress" && running?.lastRun == .running
      && running?.settledOverride == .settled,
    "an active run takes precedence over a stale settlement marker")
  let statuses: [(String, T3Thread.RunStatus, String)] = [
    ("preparing", .preparing, "Preparing"), ("queued", .queued, "Queued"),
    ("starting", .starting, "Starting"), ("running", .running, "In progress"),
    ("waiting", .waiting, "Waiting"), ("completed", .completed, "Completed"),
    ("interrupted", .interrupted, "Interrupted"), ("failed", .failed, "Run failed"),
    ("cancelled", .cancelled, "Cancelled"), ("rolled_back", .rolledBack, "Rolled back"),
  ]
  for (raw, _, _) in statuses {
    try sql(
      """
      INSERT INTO orchestration_v2_projection_threads VALUES
        ('\(raw)', NULL, NULL, '{"settledOverride":"active"}', NULL, NULL);
      INSERT INTO orchestration_v2_projection_runs VALUES ('\(raw)', 1, '\(raw)');
      """)
  }
  try sql(
    """
    INSERT INTO orchestration_v2_projection_threads VALUES
      ('archived', NULL, NULL, '{"settledOverride":"settled"}', '2026-03-15T12:00:00Z', NULL),
      ('unknown', NULL, NULL, '{"settledOverride":"active"}', NULL, NULL);
    INSERT INTO orchestration_v2_projection_runs VALUES
      ('archived', 1, 'completed'), ('archived', 2, 'running'), ('unknown', 1, 'new_status');
    """)
  let projected = T3Sessions.read(Set(statuses.map { $0.0 } + ["archived", "unknown"]), home: home)
  for (raw, status, label) in statuses {
    let item = projected[raw]
    test.check(
      item?.lastRun == status && item?.phase == label && item?.settledOverride == .active
        && item?.archived == false,
      "T3 preserves the latest \(raw) run independently of settlement")
  }
  let archived = projected["archived"]
  test.check(
    archived?.archived == true && archived?.settledOverride == .settled
      && archived?.lastRun == .running && archived?.phase == "Archived · In progress",
    "archiving a thread does not hide a run still marked in progress")
  let unknown = projected["unknown"]
  test.check(
    unknown?.settledOverride == .active && unknown?.lastRun == nil && unknown?.phase == nil,
    "an active override alone cannot establish that an unfamiliar run is in progress")
  try sql("DROP INDEX recent")
  test.check(
    T3Sessions.read(keys, home: home)[key]?.phase == "Settled", "no scans of an unindexed run table"
  )
  try sql("CREATE INDEX recent ON orchestration_v2_projection_runs(thread_id, ordinal)")
  guard sqlite3_close(db) == SQLITE_OK else {
    throw SafetyError("A T3 fixture retained a statement.")
  }
  closed = true
  let prior = Set(try fm.contentsOfDirectory(atPath: dir.path))
  test.check(
    T3Sessions.read(keys, home: home)[key]?.phase == "In progress",
    "closed WAL database is readable")
  test.check(
    try Set(fm.contentsOfDirectory(atPath: dir.path)) == prior, "metadata reads leave no sidecars")
  try Data("invalid-environment".utf8).write(to: environment)
  test.check(
    T3Sessions.read(keys, home: home)[key]?.link == nil,
    "missing local environment disables deep links")
  for value in [
    "..", "path/slash", "invalid?prompt=x", "#x", "line\nbreak", String(repeating: "a", count: 257),
  ] {
    test.check(T3Thread(id: value, environment: local).link == nil, "invalid routing input")
  }

  var p = test.p(911501, 1, test.node, ["node", "server.cjs"])
  p.t3Thread = key
  p.t3Terminal = true
  var rows = Policy.workloads([p.pid: p], listeners: [test.l(8412, p.pid)])
  let time = Date()
  var lookup = T3Sessions()
  lookup.update(&rows, at: time, home: home)
  test.check(
    rows.first?.t3?.terminal == true && rows.first?.origin == "T3 Code"
      && rows.first?.matches("atlas preview fix-nav", alias: "") == true,
    "a detached server remains searchable by its T3 conversation and branch")
  var other = test.p(911502, p.pid, test.node, ["node", "worker.cjs"])
  other.t3Thread = "other"
  rows[0].members.append(other)
  test.check(rows[0].t3Key == nil, "conflicting T3 markers cannot identify a session")

  let native = UUID()
  func marker(_ id: String) throws -> (String, String, Bool) {
    let proc = Process()
    // Platform binaries hide launch markers on macOS. Match a T3 terminal's Node job.
    proc.executableURL = URL(fileURLWithPath: try nodeForChecks())
    proc.arguments = ["-e", "setTimeout(()=>{},15000)"]
    proc.environment = [
      "T3CODE_THREAD_ID": id, "TERM_PROGRAM": "t3code",
      "CODEX_THREAD_ID": native.uuidString, "UNRELATED_ENV": "never-in-argv",
    ]
    try proc.run()
    defer {
      if proc.isRunning { proc.terminate() }
      proc.waitUntilExit()
    }
    var tags = DPThreadTags()
    var bytes = [CChar](repeating: 0, count: 32768)
    let count = dp_args(proc.processIdentifier, &bytes, 32768, &tags)
    guard count > 0 else { throw SafetyError("Could not read the T3 fixture's process markers.") }
    let raw = String(
      decoding: bytes.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    test.check(
      !raw.contains("UNRELATED_ENV") && !raw.contains("never-in-argv")
        && !raw.contains("T3CODE_THREAD_ID"),
      "process arguments do not contain environment entries")
    func string<T>(_ value: inout T) -> String {
      withUnsafeBytes(of: &value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    return (string(&tags.codex), string(&tags.t3), tags.t3_terminal == 1)
  }
  test.check(
    try marker(key) == (native.uuidString, key, true),
    "preserve independent native IDs and the terminal marker")
  test.check(
    try marker("thread?prompt=hi").1.isEmpty, "reject malformed T3 markers before entering Swift")
  let saved = dir.appendingPathComponent("saved.sqlite")
  try fm.moveItem(at: file, to: saved)
  try fm.createSymbolicLink(at: file, withDestinationURL: saved)
  test.check(T3Sessions.read(keys, home: home).isEmpty, "T3 lookup refuses symlinks")
  print("T3 checks passed: native markers, live metadata, exact routing and closed database")
}
