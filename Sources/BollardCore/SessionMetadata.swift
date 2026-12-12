import Foundation
import SQLite3

/// Bound every local metadata lookup to indexed rows. No writes or waiting for the host.
enum SessionMetadata {
  static func database(_ file: URL) -> OpaquePointer? {
    guard let info = try? FileManager.default.attributesOfItem(atPath: file.path),
      info[.type] as? FileAttributeType == .typeRegular,
      info[.ownerAccountID] as? UInt32 == getuid()
    else { return nil }
    var connection: OpaquePointer?
    var flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
    var path = file.path
    // An exclusive rollback-mode transaction may not have a journal yet. Always
    // honor its locks. Only a closed WAL database needs a sidecar-free snapshot.
    if usesWAL(file) {
      let wal = FileManager.default.fileExists(atPath: path + "-wal")
      let shm = FileManager.default.fileExists(atPath: path + "-shm")
      guard wal == shm, !FileManager.default.fileExists(atPath: path + "-journal") else {
        return nil
      }
      if !wal {
        flags |= SQLITE_OPEN_URI
        path = file.absoluteString + "?mode=ro&immutable=1"
      }
    }
    guard sqlite3_open_v2(path, &connection, flags, nil) == SQLITE_OK, let connection
    else {
      sqlite3_close(connection)
      return nil
    }
    sqlite3_busy_timeout(connection, 0)
    sqlite3_limit(connection, SQLITE_LIMIT_LENGTH, 1_048_576)
    sqlite3_exec(connection, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF", nil, nil, nil)
    return connection
  }

  private static func usesWAL(_ file: URL) -> Bool {
    let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var versions: UInt16 = 0
    // SQLite file header bytes 18–19 are the write and read format versions.
    return pread(fd, &versions, 2, 18) == 2 && versions == 0x0202
  }

  /// Decline a changed schema rather than walking a potentially multi-gigabyte history.
  static func lookup(_ db: OpaquePointer?, _ sql: String) -> OpaquePointer? {
    guard let db else { return nil }
    let flags = UInt32(SQLITE_PREPARE_NO_VTAB)
    var plan: OpaquePointer?
    defer { sqlite3_finalize(plan) }
    guard sqlite3_prepare_v3(db, "EXPLAIN QUERY PLAN " + sql, -1, flags, &plan, nil) == SQLITE_OK,
      let plan, sqlite3_step(plan) == SQLITE_ROW, text(plan, 3)?.hasPrefix("SEARCH ") == true,
      sqlite3_step(plan) == SQLITE_DONE
    else { return nil }
    var result: OpaquePointer?
    guard sqlite3_prepare_v3(db, sql, -1, flags, &result, nil) == SQLITE_OK else { return nil }
    return result
  }

  static func row(_ query: OpaquePointer?, _ key: String, _ read: (OpaquePointer) -> Void) {
    guard let query else { return }
    key.withCString { value in
      defer {
        sqlite3_reset(query)
        sqlite3_clear_bindings(query)
      }
      guard sqlite3_bind_text(query, 1, value, -1, nil) == SQLITE_OK,
        sqlite3_step(query) == SQLITE_ROW
      else { return }
      read(query)
    }
  }

  static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
    guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
      let chars = sqlite3_column_text(statement, column)
    else { return nil }
    let length = Int(sqlite3_column_bytes(statement, column))
    guard (1...4096).contains(length),
      let value = String(
        validating: UnsafeBufferPointer(start: chars, count: length), as: UTF8.self),
      value.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return value
  }

  static func label(_ statement: OpaquePointer, _ column: Int32) -> String? {
    guard let text = text(statement, column)?.trimmingCharacters(in: .whitespaces),
      !text.isEmpty
    else { return nil }
    return String(text.prefix(100))
  }
}
