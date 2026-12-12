import Foundation

/// Repository name and branch for a directory, from the checkout's HEAD file. No git binary involved.
public struct Checkout: Sendable, Equatable {
  /// The repository's own name; for a linked worktree, the name of the repository it belongs to.
  public var name: String
  public var branch: String
  public var directory: String?
  public init(name: String, branch: String, directory: String? = nil) {
    self.directory = directory
    self.name = name
    self.branch = branch
  }
}

public enum Git {
  nonisolated(unsafe) private static var cache: [String: (date: Date, value: Checkout?)] = [:]
  private static let lock = NSLock()

  public static func checkout(for directory: String) -> Checkout? {
    guard !directory.isEmpty else { return nil }
    if let hit = lock.withLock({ cache[directory] }), Date().timeIntervalSince(hit.date) < 10 {
      return hit.value
    }
    let value = read(directory)
    lock.withLock {
      if cache.count >= 500 { cache.removeAll(keepingCapacity: true) }
      cache[directory] = (Date(), value)
    }
    return value
  }

  private static func repositoryName(_ directory: URL) -> String {
    let leaf = directory.lastPathComponent
    guard ["main", "master", "trunk"].contains(leaf) else { return leaf }
    let container = directory.deletingLastPathComponent()
    var folder: ObjCBool = false
    guard container.path != "/",
      FileManager.default.fileExists(
        atPath: container.appendingPathComponent("worktrees").path, isDirectory: &folder
      ), folder.boolValue
    else { return leaf }
    return container.lastPathComponent
  }

  private static func metadata(_ file: URL) -> String? {
    guard let data = MetadataFile.read(file, maxBytes: 8192, owned: false) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  public static func read(_ directory: String) -> Checkout? {
    guard directory.hasPrefix("/") else { return nil }
    var url = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL
    for _ in 0..<12 {
      let dotGit = url.appendingPathComponent(".git")
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) {
        var gitDirectory = dotGit
        var name = repositoryName(url)
        if !isDirectory.boolValue {
          // A worktree's .git is a file: "gitdir: /repo/.git/worktrees/<name>"
          guard let text = metadata(dotGit),
            let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") })
          else { return nil }
          let path = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
          guard !path.isEmpty, !path.contains("\0") else { return nil }
          gitDirectory =
            URL(fileURLWithPath: path, isDirectory: true, relativeTo: url).standardizedFileURL
          if let range = gitDirectory.path.range(of: "/.git/worktrees/", options: .backwards) {
            name = repositoryName(
              URL(
                fileURLWithPath: String(gitDirectory.path[..<range.lowerBound]), isDirectory: true))
          }
        }
        guard let head = metadata(gitDirectory.appendingPathComponent("HEAD"))
        else { return nil }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, line.rangeOfCharacter(from: .controlCharacters) == nil else {
          return nil
        }
        let branch =
          line.hasPrefix("ref: refs/heads/") ? String(line.dropFirst(16)) : String(line.prefix(8))
        return Checkout(name: name, branch: branch, directory: url.path)
      }
      let parent = url.deletingLastPathComponent()
      if parent.path == url.path { break }
      url = parent
    }
    return nil
  }
}
