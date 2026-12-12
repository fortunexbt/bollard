import CryptoKit
import Foundation

/// A user-declared supervisor script that knows how to shut its service down cleanly.
/// Stop signals the controller instead of the tree; it saves, backs up and exits on its own.
/// Declared in `~/Library/Application Support/Bollard/controllers.json`:
/// `{"controllers": [{"directory": "~/path", "script": "control.py", "sha256": "…", "label": "…"}]}`.
/// A controller whose script no longer matches its fingerprint loses the integration until the
/// fingerprint is updated, so an edited script is never trusted silently.
public struct ControllerScript: Equatable, Sendable {
  public var directory: URL
  public var script: String
  public var sha256: String
  public var label: String
  public var stopTimeout: TimeInterval

  fileprivate var scriptURL: URL {
    directory.appendingPathComponent(script, isDirectory: false).standardizedFileURL
  }

  func verified() -> ControllerScript? {
    guard let data = MetadataFile.read(scriptURL, maxBytes: 999_999, owned: false) else {
      return nil
    }
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return hash == sha256 ? self : nil
  }
}

public enum Controllers {
  /// Overridable so checks can point at a disposable config.
  nonisolated(unsafe) public static var file = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Bollard/controllers.json")
  nonisolated(unsafe) private static var cached: (date: Date?, controllers: [ControllerScript]) = (
    nil, []
  )
  private static let lock = NSLock()

  /// Declared controllers, reread when the config file changes.
  public static func all() -> [ControllerScript] {
    lock.lock()
    defer { lock.unlock() }
    // FileManager, not URL.resourceValues: the URL caches attribute reads.
    let date =
      (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    if date == cached.date, date != nil { return cached.controllers }
    cached = (date, load())
    return cached.controllers
  }
  private static func load() -> [ControllerScript] {
    guard let data = MetadataFile.read(file, maxBytes: 1_048_576),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let entries = json["controllers"] as? [[String: Any]]
    else { return [] }
    return entries.compactMap { e in
      guard let directory = e["directory"] as? String, let script = e["script"] as? String,
        let sha = e["sha256"] as? String
      else { return nil }
      return ControllerScript(
        directory: URL(fileURLWithPath: (directory as NSString).expandingTildeInPath)
          .standardizedFileURL,
        script: script, sha256: sha.lowercased(),
        label: e["label"] as? String ?? "Controller · stops its service cleanly",
        stopTimeout: e["timeout"] as? TimeInterval ?? 60)
    }
  }
  private static func candidate(_ p: Proc) -> Bool {
    p.args.count == 3 && p.args[2] == "run" && !p.cwd.isEmpty
      && Program.runtime(for: p.base)?.prefix == "python"
  }

  private static func declaration(for p: Proc, in entries: [ControllerScript]) -> ControllerScript?
  {
    let directory = URL(fileURLWithPath: p.cwd, isDirectory: true).standardizedFileURL
    let script = URL(fileURLWithPath: p.args[1], isDirectory: false, relativeTo: directory)
      .absoluteURL.standardizedFileURL
    return entries.first { $0.directory.path == directory.path && $0.scriptURL.path == script.path }
  }

  /// Read the configuration once per snapshot with a possible controller. Its ancestors must
  /// stay protected even if the script was edited and can no longer be trusted to handle Stop.
  static func declarations(in processes: [Int32: Proc], fresh: Bool = false) -> [Int32:
    ControllerScript]
  {
    let me = getuid()
    let candidates = processes.values.filter { candidate($0) && $0.uid == me && !$0.zombie }
    guard !candidates.isEmpty else { return [:] }
    let entries = fresh ? load() : all()
    guard !entries.isEmpty else { return [:] }
    var found: [Int32: ControllerScript] = [:]
    for p in candidates { found[p.pid] = declaration(for: p, in: entries) }
    return found
  }

  /// The declared controller this process is, if its directory, arguments and script hash match.
  public static func match(_ p: Proc) -> ControllerScript? {
    guard candidate(p) else { return nil }
    return declaration(for: p, in: all())?.verified()
  }
}
