import Darwin
import Dispatch
import Foundation

/// A local reference only. Discovery never reads image data or adds it to the shared shelf.
public struct ProjectCapture: Sendable, Identifiable, Hashable {
  public let id: String
  public let url: URL
  public let date: Date
  public let project: String
  fileprivate let folder: CaptureFolder

  fileprivate init?(_ file: CaptureEntry, folder: CaptureFolder, now: Date) {
    let info = file.info
    let age = now.timeIntervalSince(file.date)
    guard file.imageFile, (1...64 * 1024 * 1024).contains(info.st_size), age >= 0, age < 86_400
    else { return nil }
    url = file.url
    date = file.date
    self.folder = folder
    project = folder.url.lastPathComponent
    let modified = info.st_mtimespec
    let changed = info.st_ctimespec
    id =
      "capture:\(info.st_dev):\(info.st_ino):\(info.st_size):\(modified.tv_sec).\(modified.tv_nsec)"
      + ":\(changed.tv_sec).\(changed.tv_nsec):\(url.path)"
  }

  package func checkIdentity() throws {
    guard folder.current != nil, let file = CaptureEntry(url), file.canonical,
      ProjectCapture(file, folder: folder, now: Date())?.id == id
    else { throw SafetyError("This screenshot changed or expired. Refresh previews.") }
  }

  public func verifiedURL() throws -> URL {
    try checkIdentity()
    guard let checked = PreviewShelf.image(at: url.path)
    else { throw SafetyError("This screenshot could not be opened.") }
    return checked
  }
}

/// Follow the folder originally selected, even if its first screenshot is replaced.
private struct CaptureFolder: Hashable, Sendable {
  let url: URL
  let device: dev_t
  let inode: ino_t

  init(_ project: CaptureEntry) {
    url = project.url
    device = project.info.st_dev
    inode = project.info.st_ino
  }

  var current: CaptureEntry? {
    guard let entry = CaptureEntry(url), entry.directory, entry.canonical,
      entry.info.st_dev == device, entry.info.st_ino == inode
    else { return nil }
    return entry
  }
}

private struct CaptureEntry {
  let url: URL
  let info: stat
  let date: Date

  init?(_ url: URL) {
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_uid == getuid(),
      info.st_flags & UInt32(UF_HIDDEN | SF_DATALESS) == 0
    else { return nil }
    self.url = url
    self.info = info
    date = Date(
      timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
        + Double(info.st_mtimespec.tv_nsec) / 1e9)
  }

  var directory: Bool { info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) }

  var imageFile: Bool {
    info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
      && ["png", "jpg", "jpeg", "webp"].contains(url.pathExtension.lowercased())
  }

  var canonical: Bool {
    // Foundation shortens /private/var to /var even when no component changed.
    guard let resolved = realpath(url.path, nil) else { return false }
    defer { free(resolved) }
    return String(cString: resolved) == url.path
  }

  static func newest(_ a: Self, _ b: Self) -> Bool {
    a.date == b.date ? a.url.path < b.url.path : a.date > b.date
  }
}

public enum ProjectCaptures {
  package struct Snapshot {
    package let files: [ProjectCapture]
    fileprivate let watched: [CaptureEntry]
  }

  private static func entries(_ directory: CaptureEntry, limit: Int, remaining: inout Int)
    -> [CaptureEntry]
  {
    guard remaining > 0, !Task.isCancelled, directory.canonical,
      let children = FileManager.default.enumerator(
        at: directory.url, includingPropertiesForKeys: [], options: [.skipsSubdirectoryDescendants])
    else { return [] }
    var result: [CaptureEntry] = []
    for case let url as URL in children.prefix(min(remaining, limit)) {
      if Task.isCancelled { break }
      remaining -= 1
      let name = url.lastPathComponent
      guard !name.hasPrefix("."), name.rangeOfCharacter(from: .controlCharacters) == nil,
        let item = CaptureEntry(url), item.info.st_dev == directory.info.st_dev
      else { continue }
      result.append(item)
    }
    return result
  }

  private static func snapshot(_ project: CaptureEntry, now: Date, remaining: inout Int) -> Snapshot
  {
    let folder = CaptureFolder(project)
    let files = entries(project, limit: 512, remaining: &remaining)
    let runs = files.filter(\.directory).sorted(by: CaptureEntry.newest).prefix(8)
    var candidates = files
    for run in runs { candidates += entries(run, limit: 256, remaining: &remaining) }
    let ordered = candidates.filter(\.imageFile).sorted(by: CaptureEntry.newest)
    let shots = ordered.lazy.compactMap { ProjectCapture($0, folder: folder, now: now) }
    // A writer may have created an empty file and still be filling it.
    return Snapshot(files: Array(shots.prefix(12)), watched: [project] + runs + ordered.prefix(12))
  }

  public static func recent(
    root: URL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Pictures/Screenshots", isDirectory: true),
    now: Date = Date()
  ) -> [ProjectCapture] {
    guard root.isFileURL, let folder = CaptureEntry(root), folder.directory,
      let absolute = realpath(root.path, nil)
    else { return [] }
    defer { free(absolute) }
    guard
      let resolved = CaptureEntry(
        URL(fileURLWithPath: String(cString: absolute), isDirectory: true)),
      resolved.info.st_dev == folder.info.st_dev, resolved.info.st_ino == folder.info.st_ino,
      (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
    else { return [] }

    // Bound the walk even for large frame sequences. A project may have a separate run folder.
    var remaining = 4096
    let projects = entries(resolved, limit: 256, remaining: &remaining)
      .filter(\.directory).sorted(by: CaptureEntry.newest).prefix(32)
    var captures: [ProjectCapture] = []
    for project in projects {
      captures += snapshot(project, now: now, remaining: &remaining).files
    }
    captures.sort { $0.date == $1.date ? $0.url.path < $1.url.path : $0.date > $1.date }
    var seen = Set<String>()
    return captures.filter { item in
      if seen.contains(item.project) { return true }
      return seen.count < 12 && seen.insert(item.project).inserted
    }
  }

  package static func focused(_ anchor: ProjectCapture, now: Date = Date()) throws -> Snapshot {
    guard let project = anchor.folder.current else {
      throw SafetyError("The screenshot folder changed.")
    }
    var remaining = 512 + 8 * 256
    let result = snapshot(project, now: now, remaining: &remaining)
    guard anchor.folder.current != nil else { throw SafetyError("The screenshot folder changed.") }
    return result
  }

  /// No periodic scan. Only the key gallery watches its project, up to 8 runs and 12 image files.
  @concurrent
  package static func follow(
    _ anchor: ProjectCapture, update: @MainActor @Sendable ([ProjectCapture]) -> Void
  ) async throws {
    let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var sources: [DispatchSourceFileSystemObject] = []
    defer {
      signal.finish()
      for source in sources { source.cancel() }
    }
    signal.yield(())
    for await _ in events {
      if !sources.isEmpty { try await Task.sleep(for: .milliseconds(500)) }
      try Task.checkCancellation()
      let current = try focused(anchor)
      try Task.checkCancellation()
      let previous = sources
      sources = []
      defer { for source in previous { source.cancel() } }
      var changed = false
      for item in current.watched {
        let fd = open(item.url.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
          if errno == ENOENT {
            changed = true
            continue
          }
          throw SafetyError("Cannot watch this screenshot folder.")
        }
        let source = DispatchSource.makeFileSystemObjectSource(
          fileDescriptor: fd, eventMask: [.write, .attrib, .rename, .delete, .revoke],
          queue: .global(qos: .utility))
        source.setEventHandler { _ = signal.yield(()) }
        source.setCancelHandler { _ = Darwin.close(fd) }
        source.activate()
        sources.append(source)
        // Close the gap between listing and subscribing, including an atomic file replacement.
        var info = stat()
        if fstat(fd, &info) != 0 || info.st_dev != item.info.st_dev
          || info.st_ino != item.info.st_ino
          || info.st_ctimespec.tv_sec != item.info.st_ctimespec.tv_sec
          || info.st_ctimespec.tv_nsec != item.info.st_ctimespec.tv_nsec
        {
          changed = true
        }
      }
      if changed {
        signal.yield(())
        continue
      }
      try Task.checkCancellation()
      await update(current.files)
    }
  }
}
