import BollardCore
import CryptoKit
import Foundation
import Observation

/// A server Bollard has seen and can launch again with the same command and directory.
struct RecentServer: Codable, Identifiable, Equatable {
  var id: String
  var name: String
  var kind: String
  var icon: String
  var ports: [Int]
  var directory: String
  var executable: String
  var arguments: [String]
  var origin: String
  var lastSeen: Date
  var command: String {
    ([executable] + arguments.dropFirst()).map(shellQuote).joined(separator: " ")
  }
}

/// Per-project preferences and the recent-server list, stored as JSON in Application Support.
@MainActor @Observable final class History {
  nonisolated static let folder = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(
      isPreview
        ? "Library/Application Support/Bollard Preview" : "Library/Application Support/Bollard")
  private(set) var recent: [RecentServer] = []
  private(set) var pinned: Set<String> = []
  private(set) var names: [String: String] = [:]
  private struct Stored: Codable {
    var recent: [RecentServer]
    var pinned: [String]
    var names: [String: String]
  }
  private let file = History.folder.appendingPathComponent("history.json")
  @ObservationIgnored private var keys: [Identity: (cwd: String, key: String)] = [:]

  init() {
    guard !isHarness else { return }
    guard let data = try? Data(contentsOf: file),
      let stored = try? JSONDecoder().decode(Stored.self, from: data)
    else { return }
    recent = stored.recent.filter { CommandPrivacy.canRemember($0.arguments) }
    pinned = Set(stored.pinned)
    names = stored.names
  }
  /// Older releases assigned the same identity to every Node script in a directory.
  private static func legacy(_ p: Proc) -> String { "\(p.cwd)\n\(p.path)" }
  private func key(_ p: Proc) -> String {
    if let hit = keys[p.identity], hit.cwd == p.cwd { return hit.key }
    let data = Data(p.args.joined(separator: "\u{0}").utf8)
    let fingerprint = Data(SHA256.hash(data: data).prefix(16)).base64EncodedString()
    let value = Self.legacy(p) + "\n" + fingerprint
    if keys.count > 2048 { keys.removeAll(keepingCapacity: true) }
    keys[p.identity] = (p.cwd, value)
    return value
  }
  func key(_ w: Workload) -> String { key(w.root) }
  func inactive(in live: [Workload]) -> [RecentServer] {
    guard !recent.isEmpty else { return [] }
    var active = Set<String>()
    for w in live where w.section == .servers {
      active.insert(key(w))
      active.insert(Self.legacy(w.root))
    }
    return recent.filter { !active.contains($0.id) }
  }

  func remember(_ w: Workload) {
    guard w.section == .servers, w.restartReason == nil,
      !w.root.cwd.isEmpty
    else { return }
    let entry = RecentServer(
      id: key(w), name: displayName(w), kind: w.kind.name, icon: w.kind.icon, ports: w.ports,
      directory: w.root.cwd, executable: w.root.path, arguments: w.root.args, origin: w.origin,
      lastSeen: Date())
    recent.removeAll { $0.id == entry.id || $0.id == Self.legacy(w.root) }
    recent.insert(entry, at: 0)
    if recent.count > 15 { recent.removeLast(recent.count - 15) }
    save()
  }
  func forget(_ id: String) {
    recent.removeAll { $0.id == id }
    save()
  }
  func togglePin(_ w: Workload) {
    if isPinned(w) {
      pinned.remove(key(w))
      pinned.remove(Self.legacy(w.root))
    } else {
      pinned.insert(key(w))
    }
    save()
  }
  private func isPinned(_ p: Proc) -> Bool {
    guard !pinned.isEmpty else { return false }
    return pinned.contains(Self.legacy(p)) || pinned.contains(key(p))
  }
  func isPinned(_ w: Workload) -> Bool { isPinned(w.root) }
  func containsPin(_ w: Workload) -> Bool {
    !pinned.isEmpty && (isPinned(w) || w.members.contains(where: isPinned))
  }
  func rename(_ w: Workload, to name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    names[Self.legacy(w.root)] = nil
    if trimmed.isEmpty || trimmed == (w.session?.name ?? w.name) {
      names[key(w)] = nil
    } else {
      names[key(w)] = trimmed
    }
    save()
  }
  func alias(_ w: Workload) -> String? {
    guard !names.isEmpty else { return nil }
    return names[key(w)] ?? names[Self.legacy(w.root)]
  }
  func displayName(_ w: Workload) -> String { alias(w) ?? w.session?.name ?? w.name }
  private func save() {
    guard !isHarness else { return }
    try? FileManager.default.createDirectory(
      at: History.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let stored = Stored(recent: recent, pinned: Array(pinned), names: names)
    if let data = try? JSONEncoder().encode(stored) { try? data.write(to: file, options: .atomic) }
  }
}
