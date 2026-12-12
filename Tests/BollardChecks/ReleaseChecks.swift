import BollardCore
import Foundation

/// The update check trusts only a final, newer release with its own disk image from this repository.
func releaseChecks() throws {
  func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw SafetyError("Release checks: \(message)") }
  }
  try check(Release.isNewer("4.0.3", than: "4.0.2"), "a patch is newer")
  try check(Release.isNewer("4.10", than: "4.9.1"), "parts compare as numbers")
  try check(Release.isNewer("5", than: "4.9.9"), "a major is newer")
  try check(!Release.isNewer("4.0.2", than: "4.0.2"), "the same version is not newer")
  try check(!Release.isNewer("4.0", than: "4.0.0"), "missing parts count as zero")
  try check(!Release.isNewer("4.0.1", than: "4.0.2"), "an older version is not newer")
  for odd in ["4.1-beta", "", "4..1", "v4.1", "4.1.0.0.1", "4.١", "99999999999999999999"] {
    try check(!Release.isNewer(odd, than: "4.0.2"), "reject version case \(odd.count)")
  }

  func response(
    tag: String = "v4.1.0", asset: String = "Bollard-4.1.0.dmg",
    url: String =
      "https://github.com/fortunexbt/bollard/releases/download/v4.1.0/Bollard-4.1.0.dmg",
    size: Int = 9_000_000, prerelease: Bool = false
  ) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "tag_name": tag, "draft": false, "prerelease": prerelease,
      "assets": [
        [
          "name": "Bollard-4.1.0.zip", "browser_download_url": "https://github.com/x.zip",
          "size": 1,
        ],
        ["name": asset, "browser_download_url": url, "size": size],
      ],
    ])
  }
  let release = Release.newer(than: "4.0.2", in: try response())
  try check(release?.version == "4.1.0" && release?.size == 9_000_000, "read the newer release")
  try check(
    release?.download.absoluteString
      == "https://github.com/fortunexbt/bollard/releases/download/v4.1.0/Bollard-4.1.0.dmg",
    "pick the disk image")
  try check(Release.newer(than: "4.1.0", in: try response()) == nil, "nothing when current")
  try check(
    Release.newer(than: "4.0.2", in: try response(prerelease: true)) == nil, "skip prereleases")
  try check(
    Release.newer(than: "4.0.2", in: try response(asset: "Other.dmg")) == nil,
    "require Bollard's own disk image")
  for url in [
    "http://github.com/fortunexbt/bollard/releases/download/v4.1.0/Bollard-4.1.0.dmg",
    "https://example.com/fortunexbt/bollard/releases/download/v4.1.0/Bollard-4.1.0.dmg",
    "https://github.com/someone/bollard/releases/download/v4.1.0/Bollard-4.1.0.dmg",
    "https://github.com/fortunexbt/bollard/releases/download/v4.0.1/Bollard-4.1.0.dmg",
  ] {
    try check(
      Release.newer(than: "4.0.2", in: try response(url: url)) == nil,
      "reject a download outside this release")
  }
  try check(
    Release.newer(than: "4.0.2", in: try response(size: 0)) == nil, "reject an empty image")
  try check(Release.newer(than: "4.0.2", in: Data("not json".utf8)) == nil, "reject junk")
  print("Release checks passed")
}
