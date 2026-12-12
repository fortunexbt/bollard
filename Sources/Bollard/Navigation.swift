import AppKit
import BollardCore
import CryptoKit
import Foundation

enum Page: String, CaseIterable {
  case activity = "Activity"
  case previews = "Previews"
  case sessions = "Sessions"
  case projects = "Projects"
  case review = "Review"
}

enum Metric: String, CaseIterable {
  case cpu = "CPU"
  case memory = "Memory"
  case network = "Network"
  var heading: String {
    switch self {
    case .cpu: "CPU per core"
    case .memory: "Memory footprint"
    case .network: "Listening ports"
    }
  }
}

struct Group: Identifiable {
  let id: String
  let title: String
  let rows: [Workload]
  var detail: String?
  var open = true
  var directory: String?
  var memory: UInt64 = 0
  var cpu: Double = 0
  var t3: T3Thread?
}

struct StopPlan {
  let targets: [Workload]
  let signal: Signal
  let automatic: Bool

  func validated(in live: [Workload], excluding acting: Set<Identity>, pinned: (Workload) -> Bool)
    -> [Workload]
  {
    let byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
    return targets.compactMap { shown in
      guard let w = byID[shown.id], !acting.contains(w.id), !pinned(shown), !pinned(w),
        w.canBatchStop,
        w.section == shown.section, w.root.args == shown.root.args,
        w.formerAgent == shown.formerAgent,
        Set(w.members.map(\.identity)) == Set(shown.members.map(\.identity)),
        w.formerAgent == nil || w.autoCleanCandidate(at: Date()),
        !automatic || w.autoCleanCandidate(at: Date())
      else { return nil }
      return shown
    }
  }
}

extension Store {
  var all: [Workload] { scan?.workloads ?? [] }

  var reasons: [Identity: String] {
    let stamp = scan?.date
    let pins = history.pinned
    if let hit = reviewCache, hit.stamp == stamp, hit.pins == pins { return hit.reasons }
    let findings = Review.reasons(
      for: all, pinned: Set(all.filter(history.containsPin).map(\.id)), now: Date())
    reviewCache = (stamp, pins, findings)
    return findings
  }

  var origins: [(name: String, count: Int)] {
    let rows: [Workload]
    if page == .previews {
      rows =
        (scan?.sites ?? []).compactMap { workload($0.owner) } + all.filter { $0.simulator != nil }
    } else {
      rows = all
    }
    return Dictionary(grouping: rows, by: \.origin).map { ($0.key, $0.value.count) }.sorted {
      $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1
    }
  }

  /// Sorts rows in display order. Each row's key is computed once: totals sum every member
  /// process and names come from history, which is too much work to repeat per comparison.
  func ordered(_ rows: [Workload]) -> [Workload] {
    let order: WorkloadSort
    switch metric {
    case .cpu: order = .cpu
    case .memory: order = .memory
    case .network: order = .port
    case nil: order = sort
    }
    // Pins lead in the overview but not in a metric's ranking.
    let pins = metric == nil
    var keyed = rows.map { w -> (pinned: Bool, number: Double, text: String, row: Workload) in
      let number: Double
      switch order {
      case .name: number = 0
      case .port: number = Double(w.ports.first ?? .max)
      case .memory: number = -Double(w.memory)
      case .cpu: number = -w.cpu
      case .uptime: number = Double(w.root.identity.start)
      }
      return (pins && pinned(w), number, order == .name ? name(w).lowercased() : "", w)
    }
    keyed.sort { a, b in
      if a.pinned != b.pinned { return a.pinned }
      if a.number != b.number { return a.number < b.number }
      if a.text != b.text { return a.text < b.text }
      return a.row.root.pid < b.row.root.pid
    }
    return keyed.map(\.row)
  }

  private func includes(_ w: Workload) -> Bool {
    (filter == nil || w.origin == filter) && (search.isEmpty || w.matches(search, alias: name(w)))
  }
  var autoCleanReady: [Workload] {
    guard error == nil else { return [] }
    let now = Date()
    return ordered(all.filter { $0.autoCleanCandidate(at: now) && canMark($0) && includes($0) })
  }

  // MARK: Arrangement

  /// The sections you can drag on a page, in their default order. Projects follow the sort
  /// order instead, and T3 Code conversations stay first.
  static func sectionIDs(_ page: Page) -> [String] {
    switch page {
    case .activity:
      Lane.allCases.filter { $0 != .system }.map(\.rawValue)
        + ["simulators", Lane.system.rawValue, "Recent"]
    case .sessions: ["sessions", "hosts", "commands"]
    case .review: ["ready", "review", "other"]
    case .previews, .projects: []
    }
  }
  func canArrange(_ id: String) -> Bool {
    metric == nil && search.isEmpty && Self.sectionIDs(page).contains(id)
  }
  private var fullOrder: [String] {
    Arrangement.apply(Self.sectionIDs(page), saved: sectionOrder[page.rawValue] ?? [])
  }
  func arranged<T>(_ items: [T], id: (T) -> String) -> [T] {
    guard metric == nil, sectionOrder[page.rawValue] != nil else { return items }
    let order = Arrangement.apply(items.map(id), saved: fullOrder)
    let byID = Dictionary(items.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a })
    return order.compactMap { byID[$0] }
  }
  /// Moves a section into another's place on the current page.
  func moveSection(_ id: String, to target: String) {
    let order = Arrangement.move(id, to: target, in: fullOrder)
    if order != fullOrder { sectionOrder[page.rawValue] = order }
  }
  func movePage(_ page: Page, to index: Int) {
    guard let from = pageOrder.firstIndex(of: page) else { return }
    let to = max(0, min(index, pageOrder.count - 1))
    guard from != to else { return }
    var order = pageOrder
    order.remove(at: from)
    order.insert(page, at: to)
    pageOrder = order
  }

  func groups(reasons: [Identity: String]) -> [Group] {
    arranged(unarrangedGroups(reasons: reasons), id: \.id)
  }
  private func unarrangedGroups(reasons: [Identity: String]) -> [Group] {
    let sorted = ordered(all.filter { includes($0) })
    func group(_ id: String, _ title: String, _ rows: [Workload], _ detail: String? = nil) -> Group
    {
      Group(
        id: id, title: title, rows: rows, detail: detail,
        open: !collapsed.contains(id) || !search.isEmpty)
    }
    if let metric {
      let rows = sorted.filter { metric == .network ? !$0.ports.isEmpty : !$0.members.isEmpty }
      return rows.isEmpty ? [] : [group(metric.rawValue, metric.heading, rows)]
    }
    switch page {
    case .activity:
      let lanes = Dictionary(grouping: sorted.filter { !$0.isSimulator }, by: \.section)
      let devices = sorted.filter(\.isSimulator)
      let deviceGroup = devices.isEmpty ? [] : [group("simulators", "Simulators", devices)]
      let sections = Lane.allCases.compactMap { lane -> Group? in
        guard let rows = lanes[lane] else { return nil }
        return group(lane.rawValue, lane.rawValue, rows)
      }
      return sections.filter { $0.id != Lane.system.rawValue } + deviceGroup
        + sections.filter { $0.id == Lane.system.rawValue }
    case .previews: return []
    case .sessions:
      let linked = showConversations ? sorted.filter { $0.t3 != nil } : []
      let byThread = Dictionary(grouping: linked, by: { $0.t3?.id ?? "" })
      var seen = Set<String>()
      let sessionsInT3 = linked.compactMap { w -> Group? in
        guard let t3 = w.t3, seen.insert(t3.id).inserted, let rows = byThread[t3.id] else {
          return nil
        }
        let token = Data(SHA256.hash(data: Data(t3.id.utf8)).prefix(12)).base64EncodedString()
        let name = t3.title ?? w.name
        var item = group("t3:" + token, "T3 Code · " + name, rows, t3.phase)
        item.t3 = t3
        return item
      }
      let other = showConversations ? sorted.filter { $0.t3 == nil } : sorted
      let agents = other.filter { $0.section == .agents }
      let commands = other.filter { $0.section == .commands }
      let hosts = agents.filter(\.sharedHost)
      let sessions = agents.filter { !$0.sharedHost }
      return sessionsInT3
        + [
          group("sessions", "Agent sessions", sessions), group("hosts", "Shared hosts", hosts),
          group("commands", "Commands", commands),
        ].filter { !$0.rows.isEmpty }
    case .projects:
      let dev = sorted.filter { $0.section != .apps && $0.section != .system }
      let byProject = Dictionary(grouping: dev) { $0.sharedHost ? "shared" : $0.projectKey }
      let rank = Dictionary(dev.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
      let checkoutNames = Dictionary(grouping: byProject.values.compactMap { $0.first }, by: \.name)
      return byProject.compactMap { key, rows -> Group? in
        guard let w = rows.first else { return nil }
        let memory = rows.reduce(UInt64(0)) { $0 + $1.memory }
        let label =
          key == "shared"
          ? "Shared services"
          : key.hasPrefix("program:") || w.projectDirectory != nil
            ? w.name : URL(fileURLWithPath: key).lastPathComponent
        var title = label
        let customBranch = w.branch.map { $0 != "main" && $0 != "master" } ?? false
        if let path = w.projectDirectory, customBranch || (checkoutNames[w.name]?.count ?? 0) > 1 {
          let leaf = URL(fileURLWithPath: path).lastPathComponent
          let suffix =
            w.branch
            ?? (leaf != label
              ? leaf : URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent)
          if !suffix.isEmpty { title += " · " + suffix }
        }
        var result = group("project:\(key)", title, rows, memoryText(memory))
        result.directory = key.hasPrefix("/") ? key : nil
        result.memory = memory
        result.cpu = rows.reduce(0) { $0 + $1.cpu }
        return result
      }.sorted { a, b in
        guard let first = a.rows.first, let second = b.rows.first else { return a.id < b.id }
        if pinned(first) != pinned(second) { return pinned(first) }
        if a.id == "project:shared" || b.id == "project:shared" {
          return b.id == "project:shared" && a.id != b.id
        }
        if sort == .memory && a.memory != b.memory { return a.memory > b.memory }
        if sort == .cpu && a.cpu != b.cpu { return a.cpu > b.cpu }
        if sort == .name || sort == .cpu || sort == .memory {
          return (a.title, a.id) < (b.title, b.id)
        }
        return (rank[first.id] ?? .max) < (rank[second.id] ?? .max)
      }
    case .review:
      let ready = autoCleanReady
      let findings = sorted.filter { reasons[$0.id] != nil && !$0.autoCleanCandidate(at: Date()) }
      let rest = showOtherJobs ? sorted.filter { reasons[$0.id] == nil && canMark($0) } : []
      return [
        group("ready", "Abandoned helpers", ready), group("review", "Worth a look", findings),
        group("other", "Other jobs", rest),
      ].filter { !$0.rows.isEmpty }
    }
  }
  var visibleRows: [Workload] {
    groups(reasons: page == .review ? reasons : [:]).filter(\.open).flatMap(\.rows)
  }
  var servers: [Workload] { visibleRows.filter { $0.section == .servers && canMark($0) } }
  func canMark(_ w: Workload) -> Bool {
    w.canBatchStop && !history.containsPin(w) && !acting.contains(w.id)
      && (w.formerAgent == nil || w.autoCleanCandidate(at: Date()))
  }
  func canControl(_ w: Workload) -> Bool {
    !showsProcesses && w.blocked == nil && w.section != .system && page != .review
  }
  func prepare(_ rows: [Workload], signal: Signal = .terminate, automatic: Bool = false) {
    let targets = rows.filter { canMark($0) && (!automatic || $0.autoCleanCandidate(at: Date())) }
    guard !targets.isEmpty else {
      notice =
        automatic
        ? "No verified abandoned helpers. Attached or busy helpers stay running."
        : "No eligible jobs in this view."
      return
    }
    armed = nil
    plan = StopPlan(targets: targets, signal: signal, automatic: automatic)
  }
  func select(_ w: Workload) {
    pendingAction = nil
    if inspectingThread == nil { selectedThread = nil }
    if let parent = inspecting, parent != w.id {
      if let index = trail.firstIndex(of: w.id) {
        trail.removeSubrange(index...)
      } else {
        trail.append(parent)
      }
    }
    selected = w.id
    inspecting = w.id
    armed = nil
  }
  func resetSelection() {
    processFocus = nil
    processDetails = nil
    pendingAction = nil
    trail = []
    focusedThread = nil
    selectedThread = nil
    inspectingThread = nil
    inspecting = nil
    previewSelection = nil
    selected = nil
    armed = nil
    renaming = nil
    marked = []
    plan = nil
    scrollRequest += 1
  }
  func back() {
    pendingAction = nil
    renaming = nil
    armed = nil
    while let id = trail.popLast() {
      if workload(id) != nil {
        inspecting = id
        selected = id
        return
      }
    }
    if inspecting != nil, inspectingThread != nil {
      inspecting = nil
      selected = nil
      return
    }
    inspecting = nil
    inspectingThread = nil
    focusedThread = nil
    if showsProcesses || page == .previews || !visibleRows.contains(where: { $0.id == selected }) {
      selected = nil
    }
    focusRequest += 1
  }
  func escape() -> Bool {
    if renaming != nil {
      renaming = nil
    } else if plan != nil {
      plan = nil
    } else if pendingAction != nil {
      pendingAction = nil
    } else if armed != nil {
      armed = nil
    } else if inspecting != nil || inspectingThread != nil {
      back()
    } else if processDetails != nil {
      processDetails = nil
    } else if !search.isEmpty {
      search = ""
    } else if metric != nil {
      metric = nil
    } else if filter != nil {
      filter = nil
    } else if threadFilter != .all {
      threadFilter = .all
    } else {
      return false
    }
    return true
  }
}
