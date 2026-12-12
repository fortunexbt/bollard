import Darwin
import Foundation

/// A Claude Code session that the Claude desktop app can reopen.
public struct ClaudeDesktopLink: Sendable, Hashable {
  /// The desktop app's own session ID: `local_` and up to 64 letters, digits or hyphens.
  public let id: String
  public let title: String?

  package init?(id: String, title: String?) {
    guard Self.valid(id) else { return nil }
    self.id = id
    self.title = title.flatMap(sessionTitle)
  }

  /// The route the desktop app's own Dock menu and Spotlight use to continue a Code session.
  public var url: URL? { URL(string: "claude://code/continue?session=" + id) }

  static func valid(_ id: String) -> Bool {
    guard id.hasPrefix("local_") else { return false }
    let rest = id.utf8.dropFirst(6)
    return (1...64).contains(rest.count)
      && rest.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
      }
  }
}

/// Indexes the Claude desktop app's Code session records by the Claude Code CLI session they
/// continue. Only IDs, the title and archive state are decoded, never conversation bodies. A
/// record is decoded again only when its file changes.
public struct ClaudeDesktopSessions: Sendable {
  public private(set) var links: [UUID: ClaudeDesktopLink] = [:]
  /// Records decoded by the last update. The rest came from the cache.
  package private(set) var decoded = 0
  private var entries: [String: Entry] = [:]

  /// Records carry prompt snapshots and other state, usually well under 1 MB.
  private static let maxBytes = 4 * 1_048_576

  private struct Stamp: Sendable, Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanoseconds: Int
  }

  private struct Record: Decodable, Sendable {
    let sessionId: String
    let cliSessionId: String?
    let lastAssistantCliSessionId: String?
    let title: String?
    let isArchived: Bool?
    let lastActivityAt: Double?
  }

  private struct Entry: Sendable {
    let stamp: Stamp
    let record: Record?
  }

  public init() {}

  public static var defaultRoot: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/Claude/claude-code-sessions", isDirectory: true)
  }

  public mutating func update(root: URL = defaultRoot) {
    var next: [String: Entry] = [:]
    decoded = 0
    for file in Self.files(root) {
      var info = stat()
      guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
      let stamp = Stamp(
        device: info.st_dev, inode: info.st_ino, size: info.st_size,
        seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
      if let entry = entries[file.path], entry.stamp == stamp {
        next[file.path] = entry
        continue
      }
      decoded += 1
      let record = MetadataFile.read(file, maxBytes: Self.maxBytes).flatMap {
        try? JSONDecoder().decode(Record.self, from: $0)
      }
      next[file.path] = Entry(
        stamp: stamp,
        record: record.flatMap { $0.sessionId + ".json" == file.lastPathComponent ? $0 : nil })
    }
    entries = next
    var best: [UUID: (link: ClaudeDesktopLink, date: Double)] = [:]
    for entry in entries.values {
      guard let record = entry.record, record.isArchived != true,
        let link = ClaudeDesktopLink(id: record.sessionId, title: record.title)
      else { continue }
      let date = record.lastActivityAt ?? 0
      // A resumed session can hand its CLI ID on. The most recently active record keeps it.
      for raw in [record.cliSessionId, record.lastAssistantCliSessionId] {
        guard let raw, let id = UUID(uuidString: raw) else { continue }
        if let current = best[id],
          (current.date, current.link.id) >= (date, link.id)
        {
          continue
        }
        best[id] = (link, date)
      }
    }
    links = best.mapValues(\.link)
  }

  /// `<root>/<account>/<organization>/local_*.json`. Other files in those folders are skipped.
  private static func files(_ root: URL) -> [URL] {
    func folders(_ url: URL) -> [URL] {
      let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
      return names.compactMap { name in
        let child = url.appendingPathComponent(name, isDirectory: true)
        var info = stat()
        guard !name.hasPrefix("."), lstat(child.path, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFDIR
        else { return nil }
        return child
      }
    }
    return folders(root).flatMap(folders).flatMap { folder in
      ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        .filter { $0.hasPrefix("local_") && $0.hasSuffix(".json") }
        .map { folder.appendingPathComponent($0) }
    }
  }
}
