import AppKit
import BollardCore
import Security
import os

/// Keeps Bollard current without an update framework. It asks GitHub for the latest release when
/// Bollard opens and then hourly, downloads the disk image and copies the app out of it. The copy
/// must carry this app's own code-signing requirement: the same identifier from the same Developer
/// ID team. It is swapped in while Bollard has nothing open, or when you quit.
@MainActor @Observable final class Updater {
  enum State: Equatable {
    case idle, checking, latest
    case downloading(String)
    case ready(String)
    case failed(String)
  }
  private(set) var state = State.idle
  var automatic: Bool {
    didSet {
      UserDefaults.standard.set(automatic, forKey: "autoUpdate")
      schedule()
    }
  }
  /// Preview and local builds are ad hoc signed, so there is no requirement a release could meet.
  let available: Bool
  /// Whether nothing would be lost by relaunching now. Set by the app delegate.
  @ObservationIgnored var idle: () -> Bool = { false }
  @ObservationIgnored private var staged: URL?
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private let log = Logger(
    subsystem: "com.fortunexbt.bollard", category: "update")
  private static let feed = URL(
    string: "https://api.github.com/repos/fortunexbt/bollard/releases/latest")!
  private static let interval: TimeInterval = 3600
  private nonisolated static let stagePrefix = ".Bollard-update-"

  init() {
    available = !isHarness && !isPreview && Self.requirement() != nil
    automatic = UserDefaults.standard.object(forKey: "autoUpdate") as? Bool ?? true
  }

  func start() {
    guard available else { return }
    // A copy staged before a crash or a failed swap is never trusted later. Start over.
    let folder = Bundle.main.bundleURL.deletingLastPathComponent()
    for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    where name.hasPrefix(Self.stagePrefix) {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }
    schedule()
  }

  /// Off means no update requests at all until you choose Check for Updates.
  private func schedule() {
    timer?.invalidate()
    timer = nil
    guard available, automatic else { return }
    let last = UserDefaults.standard.object(forKey: "updateChecked") as? Date ?? .distantPast
    let wait = min(max(10, Self.interval - Date().timeIntervalSince(last)), Self.interval)
    let timer = Timer(fire: Date().addingTimeInterval(wait), interval: Self.interval, repeats: true)
    { [weak self] _ in
      Task { @MainActor in await self?.check() }
    }
    timer.tolerance = 300
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func check(manual: Bool = false) async {
    guard available else { return }
    switch state {
    case .checking, .downloading: return
    case .ready:
      if !manual { installIfIdle() }
      return
    default: break
    }
    state = .checking
    UserDefaults.standard.set(Date(), forKey: "updateChecked")
    do {
      var request = URLRequest(url: Self.feed, timeoutInterval: 30)
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      request.setValue("Bollard/\(version)", forHTTPHeaderField: "User-Agent")
      let (data, response) = try await Self.session.data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw UpdateError("GitHub didn’t answer the update check.")
      }
      guard let release = Release.newer(than: version, in: data) else {
        state = manual ? .latest : .idle
        return
      }
      state = .downloading(release.version)
      let bundle = Bundle.main.bundleURL
      staged = try await Task.detached(priority: .utility) {
        try await Self.stage(release, beside: bundle)
      }.value
      log.info("staged \(release.version, privacy: .public)")
      state = .ready(release.version)
      installIfIdle()
    } catch {
      log.error("update failed: \(error.localizedDescription, privacy: .public)")
      state = manual ? .failed(error.localizedDescription) : .idle
    }
  }

  /// A menu bar app rarely quits, so an automatic update relaunches it when nothing is open.
  private func installIfIdle() {
    guard automatic, idle() else { return }
    install(relaunch: true, show: false)
  }

  /// Swaps the staged copy in. Afterwards the old app is deleted, and Bollard either quits
  /// for good or reopens from the same place.
  func install(relaunch: Bool, show: Bool) {
    guard let staged else { return }
    self.staged = nil
    let bundle = Bundle.main.bundleURL
    guard renamex_np(staged.path, bundle.path, UInt32(RENAME_SWAP)) == 0 else {
      state = .failed(
        "Bollard couldn’t replace itself in \(bundle.deletingLastPathComponent().path).")
      try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
      return
    }
    try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
    log.info("installed update")
    guard relaunch else { return }
    let reopen = Process()
    reopen.executableURL = URL(fileURLWithPath: "/bin/sh")
    reopen.arguments =
      [
        "-c",
        "pid=$1 app=$2; shift 2; while kill -0 \"$pid\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$app\" \"$@\"",
        "sh", String(getpid()), bundle.path,
      ] + (show ? ["--args", "--show"] : [])
    do { try reopen.run() } catch {
      log.error("relaunch failed: \(error.localizedDescription, privacy: .public)")
    }
    NSApp.terminate(nil)
  }

  /// Quitting with an update waiting installs it, so the next launch is current.
  func installOnQuit() {
    if case .ready = state { install(relaunch: false, show: false) }
  }

  // MARK: Download and verify

  private nonisolated static let session = URLSession(configuration: .ephemeral)

  /// Downloads the disk image, copies Bollard.app out of it beside the running app (rename only
  /// works within one volume) and returns the copy once its signature checks out.
  private nonisolated static func stage(_ release: Release, beside bundle: URL) async throws -> URL
  {
    let fm = FileManager.default
    // Fail before downloading when the app's folder isn't writable.
    let folder = bundle.deletingLastPathComponent().appendingPathComponent(
      stagePrefix + UUID().uuidString)
    do { try fm.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
      throw UpdateError("Bollard can’t write to \(bundle.deletingLastPathComponent().path).")
    }
    var staged = false
    defer { if !staged { try? fm.removeItem(at: folder) } }
    let work = fm.temporaryDirectory.appendingPathComponent("Bollard-update-\(UUID().uuidString)")
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }
    let (download, response) = try await session.download(from: release.download)
    let image = work.appendingPathComponent("Bollard.dmg")
    try fm.moveItem(at: download, to: image)
    guard (response as? HTTPURLResponse)?.statusCode == 200,
      (try? fm.attributesOfItem(atPath: image.path)[.size] as? Int) == release.size
    else { throw UpdateError("The Bollard \(release.version) download was incomplete.") }

    let mount = work.appendingPathComponent("volume")
    try fm.createDirectory(at: mount, withIntermediateDirectories: false)
    try run(
      "/usr/bin/hdiutil",
      [
        "attach", "-nobrowse", "-readonly", "-noautoopen", "-quiet", "-mountpoint", mount.path,
        image.path,
      ])
    defer { try? run("/usr/bin/hdiutil", ["detach", "-force", "-quiet", mount.path]) }

    let app = folder.appendingPathComponent(bundle.lastPathComponent)
    try run("/usr/bin/ditto", [mount.appendingPathComponent("Bollard.app").path, app.path])
    try verify(app, version: release.version)
    staged = true
    return app
  }

  /// The copy must satisfy the running app's designated requirement, which names its identifier and
  /// Developer ID team, and must be the version the release promised, so an older signed build is
  /// never put back.
  private nonisolated static func verify(_ app: URL, version: String) throws {
    var code: SecStaticCode?
    let flags = SecCSFlags(
      rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
    guard let requirement = requirement(),
      SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
      SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
      let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
      info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
      info["CFBundleShortVersionString"] as? String == version
    else { throw UpdateError("Bollard \(version) didn’t pass the signature check.") }
  }

  /// This app's designated requirement, when it is signed by a Developer ID team.
  private nonisolated static func requirement() -> SecRequirement? {
    var me: SecCode?
    var code: SecStaticCode?
    var info: CFDictionary?
    var requirement: SecRequirement?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
      SecCodeCopyStaticCode(me, [], &code) == errSecSuccess, let code,
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess,
      let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
      !team.isEmpty,
      SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess
    else { return nil }
    return requirement
  }

  private nonisolated static func run(_ tool: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw UpdateError("\(URL(fileURLWithPath: tool).lastPathComponent) failed while updating.")
    }
  }
}

struct UpdateError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
