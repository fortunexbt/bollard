import Foundation

/// A published Bollard release, read from GitHub's latest-release response.
public struct Release: Equatable, Sendable {
  public let version: String
  public let download: URL
  public let size: Int

  /// The release to install: a final release newer than `current`, with its own disk image from
  /// this repository. Anything else in the response is ignored.
  public static func newer(than current: String, in data: Data) -> Release? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
      let tag = object["tag_name"] as? String, tag.hasPrefix("v")
    else { return nil }
    let version = String(tag.dropFirst())
    guard isNewer(version, than: current),
      let assets = object["assets"] as? [[String: Any]],
      let asset = assets.first(where: { $0["name"] as? String == "Bollard-\(version).dmg" }),
      let link = asset["browser_download_url"] as? String, let url = URL(string: link),
      url.scheme == "https", url.host == "github.com",
      url.path == "/fortunexbt/bollard/releases/download/v\(version)/Bollard-\(version).dmg",
      let size = asset["size"] as? Int, (1...(512 << 20)).contains(size)
    else { return nil }
    return Release(version: version, download: url, size: size)
  }

  /// Dotted numeric versions, compared part by part: 4.10 is newer than 4.9.1.
  public static func isNewer(_ candidate: String, than current: String) -> Bool {
    guard let a = parts(candidate), let b = parts(current) else { return false }
    let count = max(a.count, b.count)
    let padded = { (p: [Int]) in p + Array(repeating: 0, count: count - p.count) }
    return padded(b).lexicographicallyPrecedes(padded(a))
  }

  private static func parts(_ version: String) -> [Int]? {
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    let numbers = parts.compactMap { part in
      part.utf8.allSatisfy { (48...57).contains($0) } ? Int(part) : nil
    }
    return (1...4).contains(parts.count) && numbers.count == parts.count ? numbers : nil
  }
}
