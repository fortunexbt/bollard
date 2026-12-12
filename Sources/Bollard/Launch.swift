import AppKit
import BollardCore
import Foundation

/// Opens commands in a fresh Terminal window through a self-deleting .command file.
enum Launcher {
  static let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

  static func validate(directory: String, executable: String, arguments: [String]) throws {
    let fm = FileManager.default
    guard CommandPrivacy.canRemember(arguments) else {
      throw SafetyError("The launch arguments can’t be safely replayed.")
    }
    guard directory.hasPrefix("/"),
      (try? URL(fileURLWithPath: directory)
        .resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
      fm.isExecutableFile(atPath: directory)
    else { throw SafetyError("The project folder is no longer available.") }
    let binary = URL(fileURLWithPath: executable)
    guard executable.hasPrefix("/"), fm.isExecutableFile(atPath: executable),
      (try? binary.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
        .isRegularFile) == true
    else { throw SafetyError("The original executable is no longer available.") }
    let name = binary.lastPathComponent
    let program = Program(base: name.lowercased(), comm: name, args: arguments)
    if let script = program.script {
      let location = URL(
        fileURLWithPath: script, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
      guard fm.isReadableFile(atPath: location.path),
        (try? location.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
          .isRegularFile) == true
      else { throw SafetyError("The original script is missing or unreadable.") }
    }
    guard let shell = Bundle(url: terminal)?.executablePath, fm.isExecutableFile(atPath: shell)
    else {
      throw SafetyError("Terminal is unavailable.")
    }
  }
  /// Complete all filesystem work before requesting a stop. A stale command must leave its server running.
  static func prepare(directory: String, executable: String, arguments: [String]) throws -> URL {
    try validate(directory: directory, executable: executable, arguments: arguments)
    let command = ([executable] + arguments.dropFirst()).map(shellQuote).joined(separator: " ")
    let folder = History.folder
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let file = folder.appendingPathComponent("Launch-\(UUID().uuidString).command")
    let script =
      "#!/bin/zsh\n/bin/rm -- \"$0\"\ncd -- \(shellQuote(directory)) || exit 1\nexec \(command)\n"
    guard
      FileManager.default.createFile(
        atPath: file.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700])
    else { throw SafetyError("Couldn’t prepare a launch command.") }
    return file
  }
  static func open(_ file: URL) async throws {
    do {
      _ = try await NSWorkspace.shared.open(
        [file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    } catch {
      try? FileManager.default.removeItem(at: file)
      throw error
    }
  }
  static func restart(_ w: Workload) async throws -> Bool {
    let command = try await Task.detached(priority: .userInitiated) { () -> URL? in
      if let reason = w.restartReason { throw SafetyError(reason) }
      let file = try prepare(directory: w.root.cwd, executable: w.root.path, arguments: w.root.args)
      do {
        guard try Controller.stopForRestart(w) else {
          try? FileManager.default.removeItem(at: file)
          return nil
        }
        return file
      } catch {
        try? FileManager.default.removeItem(at: file)
        throw error
      }
    }.value
    guard let command else { return false }
    do { try await open(command) } catch {
      throw SafetyError(
        "The old job stopped, but Terminal couldn’t open. \(error.localizedDescription)")
    }
    return true
  }
  static func relaunch(_ r: RecentServer) async throws {
    let file = try await Task.detached(priority: .userInitiated) {
      try prepare(directory: r.directory, executable: r.executable, arguments: r.arguments)
    }.value
    try await open(file)
  }
  /// Installed coding agents that can be started in a project directory.
  /// Probed once: both lists sit in every row's context menu, which is rebuilt on each redraw.
  static let agents: [(name: String, path: String)] = {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let bins = [
      "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.bun/bin",
      "\(home)/.npm-global/bin",
    ]
    return [
      ("Claude Code", "claude"), ("Codex", "codex"), ("Gemini CLI", "gemini"),
      ("OpenCode", "opencode"), ("Aider", "aider"),
    ].compactMap { name, binary in
      bins.lazy.map { "\($0)/\(binary)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
        .map { (name, $0) }
    }
  }()
  static func agent(_ path: String, in directory: String) async throws {
    let file = try await Task.detached(priority: .userInitiated) {
      try prepare(directory: directory, executable: path, arguments: [path])
    }.value
    try await open(file)
  }
  /// Editors and terminals installed on this Mac, for "Open in".
  static let editors: [String] = {
    ["Visual Studio Code", "Cursor", "Zed", "Xcode", "Ghostty", "iTerm", "Warp", "Terminal"].filter
    {
      FileManager.default.fileExists(atPath: appPath($0))
    }
  }()
  static func appPath(_ name: String) -> String {
    name == "Terminal" ? terminal.path : "/Applications/\(name).app"
  }
  static func openIn(_ name: String, _ folder: String) {
    NSWorkspace.shared.open(
      [URL(fileURLWithPath: folder)], withApplicationAt: URL(fileURLWithPath: appPath(name)),
      configuration: NSWorkspace.OpenConfiguration())
  }
  /// Markdown summary a user can paste into an agent prompt.
  static func agentContext(_ w: Workload, displayName: String) -> String {
    var lines = ["## \(displayName) (\(w.kind.name))"]
    if let url = w.url { lines.append("- URL \(url.absoluteString)") }
    lines.append(
      "- PID \(w.root.pid), \(w.members.count) process\(w.members.count == 1 ? "" : "es"), started by \(w.origin), up \(uptimeText(w.uptime))"
    )
    if !w.root.cwd.isEmpty {
      lines.append("- Directory: `\(w.root.cwd)`" + (w.branch.map { " on `\($0)`" } ?? ""))
    }
    if let warning = w.sessionWarning { lines.append("- \(warning)") }
    if w.section == .agents { lines.append("- \(w.helpers.count) helper groups") }
    lines.append(
      "- Physical footprint \(memoryText(w.memory)), CPU \(String(format: "%.0f%%", w.cpu))")
    for l in w.listeners where l.transport != .unix {
      lines.append("- Listening on \(l.text)" + (l.wildcard ? " (all interfaces)" : ""))
    }
    for c in w.cautions { lines.append("- Note: \(c)") }
    if let reason = w.blocked {
      lines.append("- Inspect only. \(reason)")
    } else if w.section == .servers || w.section == .background {
      lines.append("- Bollard target pid:\(w.root.pid). Recheck the process before any action.")
    }
    return lines.joined(separator: "\n")
  }
}
