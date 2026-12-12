import Foundation

/// Qualified searches keep a port from also selecting a process with the same number.
package enum SearchTarget: Equatable {
  case port(Int)
  case process(Int32)

  package init?(_ term: Substring) {
    let value: Substring
    let pid = term.hasPrefix("pid:")
    if pid {
      value = term.dropFirst(4)
    } else if term.hasPrefix("port:") {
      value = term.dropFirst(5)
    } else if term.first == ":" {
      value = term.dropFirst()
    } else {
      return nil
    }
    guard value.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int32(value), number > 0
    else { return nil }
    self = pid ? .process(number) : .port(Int(number))
  }
}

/// Evidence accumulates only between consecutive, measured samples of one process generation.
public struct Activity: Sendable {
  public private(set) var busyFor: TimeInterval = 0
  public private(set) var quietFor: TimeInterval = 0
  public private(set) var growth = 0
  public private(set) var memoryGrowth: UInt64 = 0
  private var last: Date?
  private var baseline: (date: Date, count: Int)?
  private var increments = 0
  private var previous: Int?
  private var memoryFloor: (date: Date, bytes: UInt64)?
  private var memoryStep: UInt64 = 0
  private var rises = 0
  package static let activeGrowth: UInt64 = 16 * 1024 * 1024
  public init() {}

  public mutating func record(cpu: Double?, threads: Int?, memory: UInt64? = nil, at now: Date) {
    let elapsed = last.map { now.timeIntervalSince($0) } ?? 0
    if elapsed < 0 || elapsed > 90 || cpu == nil { self = Activity() }
    let duration = last == nil ? 0 : elapsed
    last = now
    busyFor = (cpu ?? 0) >= 50 ? busyFor + duration : 0
    quietFor = (cpu ?? 1) < 0.5 ? quietFor + duration : 0
    observeMemory(memory, at: now)
    if let previous, let threads, threads > previous { quietFor = 0 }
    defer { previous = threads }
    guard let threads, let first = baseline, now.timeIntervalSince(first.date) <= 120,
      threads >= first.count
    else {
      baseline = threads.map { (now, $0) }
      growth = 0
      increments = 0
      return
    }
    if threads > (previous ?? threads) { increments += 1 }
    growth = increments >= 3 && threads >= 64 ? threads - first.count : 0
  }

  private mutating func observeMemory(_ bytes: UInt64?, at now: Date) {
    memoryGrowth = 0
    guard let bytes, let first = memoryFloor, now.timeIntervalSince(first.date) <= 120,
      bytes >= first.bytes
    else {
      memoryFloor = bytes.map { (now, $0) }
      memoryStep = bytes ?? 0
      rises = 0
      return
    }
    // Count distinct rises. A single allocation followed by small fluctuations is common.
    if bytes >= memoryStep && bytes - memoryStep >= Self.activeGrowth {
      quietFor = 0
      memoryStep = bytes
      rises += 1
    }
    let delta = bytes - first.bytes
    if rises >= 3 && delta >= max(512 * 1024 * 1024, first.bytes / 4) {
      memoryGrowth = delta
    }
  }

  public var warning: String? {
    if growth >= 32 { return "+\(growth) threads in ≤2m" }
    if memoryGrowth > 0 { return "+\(memoryText(memoryGrowth)) in ≤2m" }
    if busyFor >= 30 { return "≥50% CPU for \(uptimeText(busyFor))" }
    return nil
  }

  package func stillQuiet(cpuThen: UInt64, cpuNow: UInt64, now: Date) -> Bool {
    guard let last, quietFor >= 60, cpuNow >= cpuThen else { return false }
    let elapsed = now.timeIntervalSince(last)
    guard (0...45).contains(elapsed) else { return false }
    return Double(cpuNow - cpuThen) < max(0.1, elapsed) * 5_000_000
  }
}

/// Direct children are the helper boundaries. A runner such as npm and its own children stay together.
public struct Helper: Identifiable, Sendable {
  public var root: Proc
  public var members: [Proc]
  public var id: Identity { root.identity }
  public var memory: UInt64 { members.reduce(0) { $0 + $1.memory } }
  public var cpu: Double { members.reduce(0) { $0 + $1.cpu } }
  public var threads: Int? {
    guard members.allSatisfy({ $0.threadCount != nil }) else { return nil }
    return members.reduce(0) { $0 + ($1.threadCount ?? 0) }
  }
  public var alert: Proc? { members.first { $0.activity.warning != nil } }
  public var warning: String? {
    let active = members.compactMap(\.runnableThreads).reduce(0, +)
    if active >= ThreadCounts.busyThreshold { return "\(active) runnable threads" }
    return alert?.activity.warning
  }
  public func matches(_ term: Substring) -> Bool {
    if case .process(let pid) = SearchTarget(term) { return members.contains { $0.pid == pid } }
    if let pid = Int32(term) { return members.contains { $0.pid == pid } }
    return title.lowercased().contains(term)
      || members.contains { p in
        p.base.contains(term) || p.program.names.contains { $0.contains(term) }
      }
  }
  public var quiet: Bool { !members.isEmpty && members.allSatisfy { $0.activity.quietFor >= 180 } }
  public var threadID: UUID? {
    let ids = Set(members.compactMap(\.codexThread))
    return ids.count == 1 ? ids.first : nil
  }
  public var title: String {
    for p in members {
      if p.base == "bollard" { return "Bollard" }
      if p.base == "safaridriver" { return "Safari Driver" }
      if p.base == "mcpbridge" { return "Xcode Bridge" }
      if p.base == "node_repl" { return "Node REPL" }
      if let name = p.program.mcpName, name != "mcp" {
        switch name {
        case "playwright-mcp", "@playwright/mcp", "mcp-playwright": return "Playwright"
        case "chrome-devtools-mcp": return "Chrome DevTools"
        case "mobilebuildmcp": return "MobileBuild"
        case "mcp-for-blender", "blender-mcp": return "Blender"
        case "n8n-mcp": return "n8n"
        case "xcodebuildmcp": return "XcodeBuildMCP"
        default: return name
        }
      }
    }
    if let runtime = root.program.runtime, root.program.script == nil { return runtime }
    return root.program.target.isEmpty ? root.comm : root.program.target
  }
}

extension Workload {
  public var sharedHost: Bool {
    section == .agents && kind.name == "Codex" && Policy.codexService(root) != nil
  }

  public var jobTitle: String {
    let program = lead.program
    if section == .agents { return session?.name ?? (sharedHost ? name : kind.name) }
    if let script = program.script, !program.named, !script.isEmpty {
      let filename = String(script.split(separator: "/").last ?? "")
      if !filename.isEmpty, filename.utf8.count <= 160,
        filename.rangeOfCharacter(from: .controlCharacters) == nil,
        !CommandPrivacy.containsSensitiveArguments([filename])
      {
        return filename
      }
    }
    if section == .servers {
      if let action = program.words.first(where: {
        ["dev", "preview", "start", "serve"].contains($0)
      }) {
        return kind.name + " " + action
      }
      if kind.name == "Vite" { return "Vite dev" }
      return kind.name
    }
    // Keep source, paths and flags behind the explicit Command disclosure.
    if Policy.shells.contains(lead.base), program.wrapper {
      if kind.name != "Shell script" { return kind.name }
      if members.contains(where: { $0.base == "ssh" }) { return "SSH command" }
      if program.summary.hasPrefix("until ") || program.summary.hasPrefix("while ") {
        return "Shell loop"
      }
      return "Shell task"
    }
    if lead.base == "ssh", kind.name != "SSH tunnel" { return "SSH command" }
    if lead.base == "git" {
      if let action = program.words.first,
        [
          "fetch", "pull", "push", "clone", "status", "log", "diff",
          "commit", "rebase", "merge", "checkout", "worktree",
        ].contains(action)
      {
        return "Git " + action
      }
      return "Git task"
    }
    if program.wrapper, ["npm", "pnpm", "yarn", "bun", "npx"].contains(lead.base),
      let task = program.words.first,
      ["dev", "test", "lint", "build", "start", "serve", "preview", "install"].contains(task)
    {
      return lead.base + " " + task
    }
    return kind.name
  }

  public var helpers: [Helper] {
    guard section == .agents else { return [] }
    let children = Dictionary(grouping: members, by: \.parent)
    var seen: Set<Int32> = [root.pid]
    return (children[root.pid] ?? []).map { child in
      var pending = [child]
      var group: [Proc] = []
      while let p = pending.popLast() {
        guard seen.insert(p.pid).inserted else { continue }
        group.append(p)
        pending.append(contentsOf: children[p.pid] ?? [])
      }
      return Helper(root: child, members: group)
    }
  }

  public var sessionWarning: String? {
    guard let p = members.first(where: { $0.activity.warning != nil }),
      let warning = p.activity.warning
    else { return nil }
    return p.pid == root.pid ? warning : "\(p.comm) · \(warning)"
  }

  public var canBatchStop: Bool {
    (section == .servers || section == .background) && blocked == nil && !members.isEmpty
      && launchdLabel == nil && controller == nil && excluded.isEmpty && !suspended
      && !members.contains(where: Policy.protected)
  }

  /// A quiet attached helper is still part of a live session. Only a witnessed owner exit qualifies.
  public func autoCleanCandidate(at now: Date) -> Bool {
    guard formerAgent != nil, let detachedSince, now.timeIntervalSince(detachedSince) >= 60,
      orphan, section == .background, root.parent == 1, canBatchStop, knownHelper,
      listeners.isEmpty,
      members.allSatisfy({
        !$0.foreground && !$0.hasTerminal && !$0.t3Terminal && ($0.threadCount ?? 0) > 0
          && $0.runnableThreads == 0
          && $0.activity.stillQuiet(cpuThen: $0.cpuTime, cpuNow: $0.cpuTime, now: now)
      }),
      members.allSatisfy({ $0.activity.warning == nil && !$0.path.isEmpty && !$0.args.isEmpty })
    else { return false }
    return true
  }

  public func matches(_ query: String, alias: String) -> Bool {
    let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
    guard !terms.isEmpty else { return true }
    let labels = [
      alias, name, detail, kind.name, jobTitle, provenance, origin, branch ?? "", lead.cwd,
      section.rawValue, launchdLabel ?? "", formerAgentName ?? "", session?.name ?? "",
      session?.id.uuidString ?? "", t3?.title ?? "", t3?.source ?? "", t3?.phase ?? "",
      t3?.provider ?? "", t3?.branch ?? "",
    ]
    let text = labels.joined(separator: " ").lowercased()
    return terms.allSatisfy { term in
      if let target = SearchTarget(term) {
        switch target {
        case .port(let port): return ports.contains(port)
        case .process(let pid): return root.pid == pid || members.contains { $0.pid == pid }
        }
      }
      if let n = Int(term) {
        return ports.contains(n) || root.pid == n || members.contains { $0.pid == n }
      }
      if text.contains(term) { return true }
      if conversations.values.contains(where: { $0.localizedCaseInsensitiveContains(String(term)) })
      {
        return true
      }
      return members.contains { p in
        if let thread = p.codexThread, thread.uuidString.lowercased().contains(term) { return true }
        return (section == .agents || isSimulator)
          && (p.base.contains(term) || p.program.names.contains { $0.contains(term) })
      }
    }
  }
}

extension Proc {
  fileprivate var hasOwnershipEvidence: Bool {
    pid > 1 && identity.start != 0 && identity.unique != 0 && identity.version != 0
      && uid == getuid() && !zombie && !path.isEmpty && !args.isEmpty
  }

  fileprivate var recognizedHelper: Bool {
    guard !Policy.shells.contains(base), Policy.agent(self) == nil else { return false }
    return base == "mcpbridge" || base == "node_repl" || base == "safaridriver"
      || (base == "bollard" && args.contains("--mcp"))
      || (program.mcpName != nil && (program.named || args.contains("--mcp")))
  }
}

/// Retain the agent's identity only while its previously attached helper is demonstrably orphaned.
package struct AgentOwnership {
  package init() {}
  struct Owner {
    var id: Identity
    var name: String
    var recognized: Bool
  }
  private var attached: [Identity: Owner] = [:]
  private var detached: [Identity: (owner: Owner, since: Date)] = [:]

  package mutating func update(_ rows: inout [Workload], live: [Int32: Proc], now: Date) {
    detached = detached.filter {
      live[$0.key.pid]?.identity == $0.key && live[$0.key.pid]?.parent == 1
    }
    for (helper, owner) in attached {
      guard let p = live[helper.pid], p.identity == helper, p.parent == 1,
        live[owner.id.pid] == nil
      else { continue }
      detached[helper] = (owner, now)
    }
    attached.removeAll(keepingCapacity: true)
    for i in rows.indices {
      let w = rows[i]
      if w.section == .agents {
        guard let agent = live[w.root.pid], agent.identity == w.id, agent.hasOwnershipEvidence,
          let name = Policy.agent(agent)
        else { continue }
        for member in w.members where member.parent == agent.pid {
          guard let child = live[member.pid], child.identity == member.identity,
            child.hasOwnershipEvidence, child.parent == agent.pid,
            child.parentUnique == agent.identity.unique, !Policy.shells.contains(child.base)
          else { continue }
          attached[child.identity] = Owner(
            id: agent.identity, name: name, recognized: child.recognizedHelper)
        }
      } else if let (owner, since) = detached[w.id], w.orphan {
        rows[i].formerAgent = owner.id
        rows[i].formerAgentName = owner.name
        // Keep unknown branches out of ordinary bulk actions without granting cleanup eligibility.
        rows[i].detachedSince = owner.recognized ? since : nil
      }
    }
  }
}

public enum Review {
  /// Only high-confidence leftovers are preselected. All other findings are for inspection.
  public static func reasons(for rows: [Workload], pinned: Set<Identity>, now: Date) -> [Identity:
    String]
  {
    struct Command: Hashable {
      var directory: String
      var path: String
      var args: [String]
    }
    func key(_ w: Workload) -> Command {
      Command(directory: w.root.cwd, path: w.root.path, args: w.root.args)
    }
    let work = rows.filter { $0.section == .servers || $0.section == .background }
    let copies = Dictionary(grouping: work.filter { !$0.root.args.isEmpty }, by: key)
    var reasons: [Identity: String] = [:]
    for w in rows where !pinned.contains(w.id) {
      if let counts = w.threads, counts.busy {
        reasons[w.id] = counts.activeLabel + " threads · " + String(w.members.count) + " processes"
        continue
      }
      if w.section == .agents || w.section == .commands {
        if let warning = w.sessionWarning {
          reasons[w.id] = warning
        } else if w.section == .agents && w.members.count >= 11 {
          let quiet = w.helpers.filter(\.quiet)
          let memory = quiet.reduce(0) { $0 + $1.memory }
          if quiet.count >= 10 && memory >= 500_000_000 {
            reasons[w.id] = "\(quiet.count) quiet helpers · \(memoryText(memory)) · still attached"
          }
        }
        continue
      }
      guard w.section == .servers || w.section == .background, w.blocked == nil,
        w.launchdLabel == nil, w.controller == nil
      else { continue }
      if w.autoCleanCandidate(at: now) {
        reasons[w.id] = "\(w.formerAgentName ?? "Agent") exited · quiet helper"
      } else if let warning = w.sessionWarning {
        reasons[w.id] = warning
      } else if w.orphan {
        reasons[w.id] = "Parent exited"
      } else if w.suspended {
        reasons[w.id] = "Suspended"
      } else if let same = copies[key(w)], same.count > 1 {
        reasons[w.id] = "\(same.count) copies of the same command"
      } else if w.root.parent == 1 && w.uptime >= 3600 {
        reasons[w.id] = "Detached for over an hour"
      } else if w.exposed && w.section == .servers {
        reasons[w.id] = "Listening on all interfaces"
      }
    }
    return reasons
  }
}

public struct AgentSession: Sendable {
  public let id: UUID
  public let name: String?
  public let status: String?
  public let updated: Date?

  package static func read(
    _ p: Proc, at now: Date, home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> Self? {
    guard Policy.agent(p) == "Claude Code" else { return nil }
    struct Record: Decodable {
      let pid: Int32
      let sessionId: UUID
      let startedAt: Double
      let updatedAt: Double?
      let status: String?
      let name: String?
    }
    let file = home.appendingPathComponent(".claude/sessions/\(p.pid).json")
    guard let data = MetadataFile.read(file, maxBytes: 64 * 1024),
      let record = try? JSONDecoder().decode(Record.self, from: data), record.pid == p.pid,
      abs(record.startedAt / 1000 - Double(p.identity.start) / 1e6) < 30,
      record.startedAt / 1000 <= now.timeIntervalSince1970 + 1
    else { return nil }
    let updated = record.updatedAt.flatMap { value -> Date? in
      guard value >= record.startedAt && value / 1000 <= now.timeIntervalSince1970 + 1 else {
        return nil
      }
      return Date(timeIntervalSince1970: value / 1000)
    }
    return Self(
      id: record.sessionId, name: record.name.flatMap(sessionTitle),
      status: ["busy", "idle"].contains(record.status ?? "") ? record.status : nil, updated: updated
    )
  }
}

extension Workload {
  /// Only IDs that agree throughout a subtree can identify it. A shared host does not confer an ID.
  public var threadID: UUID? {
    guard !sharedHost else { return nil }
    let ids = Set(members.compactMap(\.codexThread))
    return ids.count == 1 ? ids.first : nil
  }
  public var projectKey: String {
    if let directory = projectDirectory,
      !directory.isEmpty && directory != "/" && directory != NSHomeDirectory()
    {
      return directory
    }
    return lead.cwd.isEmpty || lead.cwd == "/" || lead.cwd == NSHomeDirectory()
      ? "program:\(root.path)" : lead.cwd
  }
  public var knownHelper: Bool {
    root.recognizedHelper
      && members.contains {
        $0.identity == root.identity && $0.path == root.path && $0.args == root.args
      }
  }
}

private func sessionTitle(_ raw: String) -> String? {
  let name = String(raw.prefix(180)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  return !name.isEmpty && name.rangeOfCharacter(from: .controlCharacters) == nil ? name : nil
}

/// The title index contains no conversation bodies. Only resolve IDs observed on live processes.
package struct ThreadTitles {
  package init() {}
  private var titles: [UUID: String] = [:]
  private var modified: Date?
  private var checked: Date?
  private var requested: Set<UUID> = []
  private struct Record: Decodable {
    let id: UUID
    let threadName: String

    enum CodingKeys: String, CodingKey {
      case id
      case threadName = "thread_name"
    }
  }

  package mutating func update(
    ids: Set<UUID>, at now: Date, home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> [UUID: String] {
    guard !ids.isEmpty else {
      self = Self()
      return [:]
    }
    let same = ids == requested
    if same, let checked, (0..<10).contains(now.timeIntervalSince(checked)) { return titles }
    requested = ids
    checked = now
    let path = home.appendingPathComponent(".codex/session_index.jsonl")
    guard let info = try? FileManager.default.attributesOfItem(atPath: path.path),
      info[.type] as? FileAttributeType == .typeRegular,
      info[.ownerAccountID] as? UInt32 == getuid(),
      let date = info[.modificationDate] as? Date, let size = info[.size] as? UInt64
    else {
      titles = [:]
      modified = nil
      return [:]
    }
    if same && modified == date { return titles }
    titles.removeAll(keepingCapacity: true)
    do {
      let file = try FileHandle(forReadingFrom: path)
      defer { try? file.close() }
      let limit = 1_048_576
      if size > limit { try file.seek(toOffset: size - UInt64(limit)) }
      let data = try file.read(upToCount: limit) ?? Data()
      let decoder = JSONDecoder()
      for line in data.split(separator: 10).reversed() where line.count < 8192 {
        guard let record = try? decoder.decode(Record.self, from: line),
          ids.contains(record.id), titles[record.id] == nil
        else { continue }
        titles[record.id] = sessionTitle(record.threadName)
        if titles.count == ids.count { break }
      }
      modified = date
    } catch { modified = nil }
    return titles
  }
}
