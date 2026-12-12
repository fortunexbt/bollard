import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct SharedPreview: Identifiable, Codable, Hashable, Sendable {
  public let id: UUID
  public let date: Date
  public let title: String
  public let url: URL
  var serverFingerprint: Data?
  public var isImage: Bool { url.isFileURL }
}

/// The app, Preview build, CLI and MCP share references only. Nothing here opens a browser.
public enum PreviewShelf {
  private static let limit = 24
  private static let lifetime: TimeInterval = 24 * 60 * 60
  private static let maxBytes = 512 * 1024

  @discardableResult
  public static func record(_ target: String, title: String? = nil) throws -> SharedPreview {
    try record(target, title: title, lookup: PreviewServer.capture)
  }

  package static func record(
    _ target: String, title: String? = nil, lookup: (URL) -> PreviewServer?
  ) throws -> SharedPreview {
    guard let url = validated(target) else {
      throw SafetyError(
        "Use an HTTP(S) loopback URL without credentials or auth parameters, or an absolute path to a PNG, JPEG or WebP screenshot."
      )
    }
    let label = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let fallback =
      url.isFileURL
      ? url.lastPathComponent
      : String(
        url.absoluteString.dropFirst((url.scheme?.count ?? 0) + 3).prefix { $0 != "?" && $0 != "#" }
      )
    let name = label.isEmpty ? String(fallback.prefix(120)) : label
    guard validTitle(name) else {
      throw SafetyError("Use a single-line preview title of at most 120 characters.")
    }
    // A project may share a route before its server starts. Leave such links unbound.
    let fingerprint = url.isFileURL ? nil : lookup(url)?.fingerprint
    let item = SharedPreview(
      id: UUID(), date: Date(), title: name, url: url, serverFingerprint: fingerprint)
    _ = try update(adding: item)
    return item
  }

  public static func list() throws -> [SharedPreview] { try update() }

  public static func remove(_ id: UUID) throws { _ = try update(removing: id) }

  /// Offline metadata lookup for thumbnails and callers that only need the saved route.
  /// Use resolve(_:) before opening a web preview.
  public static func url(for id: UUID) throws -> URL { try reference(id).url }

  private static func reference(_ id: UUID) throws -> SharedPreview {
    try withShelf { records in
      guard let item = records.first(where: { $0.id == id }), valid(item, at: Date()) else {
        throw SafetyError("This preview expired or is no longer available.")
      }
      return item
    }
  }

  /// A saved route must not silently open a different project that took over the same port.
  public static func resolve(_ id: UUID) throws -> (url: URL, server: PreviewServer?) {
    try resolve(id, lookup: PreviewServer.capture)
  }

  package static func resolve(
    _ id: UUID, lookup: (URL) throws -> PreviewServer?
  ) throws -> (url: URL, server: PreviewServer?) {
    let item = try reference(id)
    if item.isImage { return (item.url, nil) }
    guard let server = try lookup(item.url) else {
      throw SafetyError(
        "Preview unavailable. Start the server and make sure only one process owns this address.")
    }
    let fingerprint = server.fingerprint
    if let expected = item.serverFingerprint, expected != fingerprint {
      throw SafetyError("The original server is no longer available. Share this preview again.")
    }

    // The lookup runs outside the lock. A concurrent open may have bound this route in the
    // meantime, and a removal or re-share must never be undone by this click.
    var bound = item
    bound.serverFingerprint = fingerprint
    try withShelf(writing: item.serverFingerprint == nil) { records in
      guard let index = records.firstIndex(where: { $0.id == id }),
        records[index] == item || records[index] == bound, valid(records[index], at: Date())
      else { throw SafetyError("This preview changed or expired. Refresh the list and try again.") }
      if records[index].serverFingerprint == nil { records[index] = bound }
    }
    return (item.url, server)
  }

  private static func valid(_ item: SharedPreview, at now: Date) -> Bool {
    let age = now.timeIntervalSince(item.date)
    return age >= 0 && age < lifetime && validTitle(item.title)
      && validated(item.isImage ? item.url.path : item.url.absoluteString) == item.url
  }

  private static func validTitle(_ title: String) -> Bool {
    !title.isEmpty && title.utf8.count <= 512 && title.count <= 120
      && title.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
  }

  /// Pasting an address is a lookup only. It never writes a shelf item or opens the network.
  package static func localRoute(_ input: String, scheme: String = "http") -> URL? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = text.lowercased()
    let target: String
    if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
      target = text
    } else if lower.hasPrefix("localhost:") || lower.hasPrefix("127.") || lower.hasPrefix("[::1]:")
    {
      target = "\(scheme)://" + text
    } else if lower.hasPrefix(":"), lower.contains(where: { "/?#".contains($0) }) {
      target = "\(scheme)://localhost" + text
    } else {
      return nil
    }
    guard let url = validated(target), url.port != nil else { return nil }
    return url
  }

  private static func validated(_ target: String) -> URL? {
    guard !target.isEmpty, target.utf8.count <= 4096,
      target.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    if target.hasPrefix("/") { return image(at: target) }
    guard let url = URL(string: target, encodingInvalidCharacters: false),
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil,
      (1...65535).contains(parts.port ?? 80)
    else { return nil }
    let octets = host.components(separatedBy: ".")
    let ipv4 =
      octets.count == 4 && octets.first == "127"
      && octets.allSatisfy { part in UInt8(part).map { String($0) == part } == true }
    guard host == "localhost" || host == "[::1]" || host == "::1" || ipv4 else { return nil }
    let authority = target.dropFirst(scheme.count + 3).prefix { !"/?#".contains($0) }
    let literal = host == "::1" ? "[::1]" : host
    guard authority.lowercased() == literal + (parts.port.map { ":\($0)" } ?? ""),
      !hasAuthParameters(parts.percentEncodedQuery),
      !hasAuthParameters(parts.percentEncodedFragment)
    else { return nil }
    return url
  }

  private static func hasAuthParameters(_ value: String?) -> Bool {
    guard var text = value?.lowercased() else { return false }
    // Hash routers and nested redirects can carry the same query parameters as the main route.
    for _ in 0..<4 {
      guard let decoded = text.removingPercentEncoding, decoded != text else { break }
      text = decoded.lowercased()
    }
    let sensitive = [
      "token", "apikey", "accesskey", "secret", "password", "passwd", "passphrase", "session",
      "authorization", "signature", "credential", "jwt", "auth", "bearer", "codeverifier", "csrf",
      "xsrf", "cookie",
    ]
    for field in text.split(whereSeparator: { "?&#;".contains($0) }) where field.contains("=") {
      let key = String(field.prefix(while: { $0 != "=" }).filter(\.isLetter))
      if ["code", "authcode", "state", "key", "sig", "pwd", "pass", "sid", "otp"].contains(key)
        || sensitive.contains(where: { key.hasPrefix($0) || key.hasSuffix($0) })
        || field.contains("=bearer ") || field.contains("=bearer+")
        || (field.contains("://") && field.contains("@"))
      {
        return true
      }
    }
    return false
  }

  package static func image(at path: String) -> URL? {
    let url = URL(fileURLWithPath: path, isDirectory: false)
    let formats: [String: UTType] = ["png": .png, "jpg": .jpeg, "jpeg": .jpeg, "webp": .webP]
    guard !path.hasPrefix("//"), let format = formats[url.pathExtension.lowercased()],
      (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
      let attributes = try? FileManager.default.attributesOfItem(atPath: path),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let size = attributes[.size] as? Int, (1...64 * 1024 * 1024).contains(size),
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      CGImageSourceGetType(source) as String? == format.identifier,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= 64_000_000 / height
    else { return nil }
    return url
  }

  package static func directory() throws -> URL {
    let fm = FileManager.default
    if let test = getenv("BOLLARD_PREVIEW_TEST_ID") {
      guard let id = UUID(uuidString: String(cString: test)) else {
        throw SafetyError("Invalid preview test identifier.")
      }
      return fm.temporaryDirectory.appendingPathComponent("bollard-preview-check-\(id.uuidString)")
    }
    return fm.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/Bollard/Previews")
  }

  private static func update(adding: SharedPreview? = nil, removing: UUID? = nil) throws
    -> [SharedPreview]
  {
    try withShelf(writing: true, creating: adding != nil) { items in
      let now = Date()
      var ids = Set<UUID>()
      items = items.filter { item in
        item.id != removing && item.url != adding?.url && valid(item, at: now)
          && ids.insert(item.id).inserted
      }
      if let adding { items.append(adding) }
      items.sort { $0.date > $1.date }
      if items.count > limit { items.removeLast(items.count - limit) }
      return items
    }
  }

  private static func withShelf<T>(
    writing: Bool = false, creating: Bool = false, _ operation: (inout [SharedPreview]) throws -> T
  ) throws -> T {
    let fm = FileManager.default
    let folder = try directory()
    let file = folder.appendingPathComponent("references.json")
    var saved: [SharedPreview] = []
    guard creating || fm.fileExists(atPath: file.path) else { return try operation(&saved) }
    try fm.createDirectory(
      at: folder, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let attributes = try fm.attributesOfItem(atPath: folder.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory,
      attributes[.ownerAccountID] as? UInt32 == getuid(),
      let mode = attributes[.posixPermissions] as? Int, mode & 0o077 == 0
    else { throw SafetyError("The Bollard preview folder must be private to your account.") }

    // Keep the lock on a separate inode. The JSON file is replaced atomically by each writer.
    let lock = open(
      folder.appendingPathComponent("shelf.lock").path,
      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | (writing ? O_EXLOCK : O_SHLOCK), 0o600)
    guard lock >= 0 else { throw SafetyError("Cannot lock the Bollard preview folder.") }
    defer { close(lock) }
    if fm.fileExists(atPath: file.path) {
      guard let data = MetadataFile.read(file, maxBytes: maxBytes) else {
        throw SafetyError("Invalid Bollard preview file.")
      }
      saved = try JSONDecoder().decode([SharedPreview].self, from: data)
    }
    var items = saved
    let result = try operation(&items)
    if writing, items != saved {
      let data = try JSONEncoder().encode(items)
      guard data.count <= maxBytes else { throw SafetyError("Preview list is too large.") }
      try data.write(to: file, options: .atomic)
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    return result
  }
}
