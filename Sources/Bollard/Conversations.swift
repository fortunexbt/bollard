import AppKit
import BollardCore
import SwiftUI

enum ConversationFilter: String, CaseIterable {
  case all = "All conversations"
  case running = "In progress"
  case settled = "Settled"
  case failed = "Failed or interrupted"
  case unknown = "Status unavailable"

  func includes(_ thread: CodexSession) -> Bool {
    switch self {
    case .all: true
    case .running: thread.status == .running
    case .settled: thread.settled
    case .failed: thread.status == .failed || thread.status == .interrupted
    case .unknown: thread.status == .unknown || thread.status == .archived
    }
  }
}

extension CodexSession {
  var settled: Bool { [.completed, .failed, .interrupted].contains(status) }

  var conversationURL: URL? {
    URL(string: "codex://threads/" + id.uuidString.lowercased())
  }

  var turnLabel: String {
    switch status {
    case .running: "Reported in progress"
    case .completed: "Last turn completed"
    case .failed: "Last turn failed"
    case .interrupted: "Last turn interrupted"
    case .archived: "Archived · no turn status"
    case .unknown: "Turn status unavailable"
    }
  }

  var roleLabel: String? {
    guard let role, !role.isEmpty else { return nil }
    let label = role.replacingOccurrences(of: "_", with: " ").replacingOccurrences(
      of: "-", with: " ")
    return label.prefix(1).uppercased() + label.dropFirst()
  }

  var contextLabel: String {
    var parts = ["Codex"]
    if let roleLabel { parts.append(roleLabel) }
    if archived && status != .archived { parts.append("Archived") }
    parts.append(String(id.uuidString.suffix(6)).lowercased())
    return parts.joined(separator: " · ")
  }

  var folder: String {
    guard !directory.isEmpty && directory != "/" else { return "Codex" }
    if directory.contains("/Documents/Codex.nosync/") || directory.contains("/Documents/Codex/") {
      return "Local"
    }
    return URL(fileURLWithPath: directory).lastPathComponent
  }
  var label: String {
    switch status {
    case .running: "In progress"
    case .completed: "Completed"
    case .failed: "Failed"
    case .interrupted: "Interrupted"
    case .archived: "Archived"
    case .unknown: "Status unavailable"
    }
  }
  var symbol: String {
    switch status {
    case .running: "waveform"
    case .completed: "checkmark.circle"
    case .failed: "exclamationmark.triangle"
    case .interrupted: "pause.circle"
    case .archived: "archivebox"
    case .unknown: "circle.dashed"
    }
  }
  var tint: Color {
    switch status {
    case .running: Color.accentColor
    case .failed, .interrupted: .orange
    default: .secondary
    }
  }
}

/// Resolve lineage before filtering. The row opens a matching thread, while the parent
/// still describes its conversation and stays available in the inspector.
struct ConversationGroup: Identifiable {
  enum Section { case current, unavailable, settled }

  let root: CodexSession
  let target: CodexSession
  let members: [CodexSession]
  let jobs: [Workload]
  let running: Int
  let updated: Date?
  let newFailures: Int
  let alerts: Int
  let sites: [SessionSite]
  let section: Section
  var siteCount: Int { sites.count }
  var id: UUID { target.id }

  init?(
    family: [CodexSession], work: [UUID: ConversationWork], failures: Set<UUID>,
    filter: ConversationFilter, terms: [Substring]
  ) {
    guard let parent = family.first else { return nil }
    let matches = family.filter { item in
      guard filter.includes(item) else { return false }
      if terms.isEmpty { return true }
      let jobs = work[item.id]?.jobs ?? []
      let helpers = work[item.id]?.helpers ?? []
      let text =
        [
          "codex", item.name, parent.name, item.id.uuidString, item.label, item.directory,
          item.roleLabel ?? "", item.role ?? "",
        ] + jobs.flatMap { [$0.name, $0.jobTitle, $0.projectKey] }
      let searchable = text.joined(separator: " ").lowercased()
      return terms.allSatisfy { term in
        if let target = SearchTarget(term) {
          switch target {
          case .port(let port): return jobs.contains { $0.ports.contains(port) }
          case .process(let pid):
            return jobs.contains { $0.members.contains { $0.pid == pid } }
              || helpers.contains { $0.matches(term) }
          }
        }
        if let pid = Int32(term) {
          return jobs.contains {
            $0.members.contains { $0.pid == pid } || $0.ports.contains(Int(pid))
          }
            || helpers.contains { $0.matches(term) }
        }
        return searchable.contains(term) || helpers.contains { $0.matches(term) }
      }
    }
    guard let first = matches.first else { return nil }
    let fresh = matches.filter { failures.contains($0.id) }
    let busy = matches.filter { $0.status != .running && (work[$0.id]?.alerts ?? 0) > 0 }
    let settled = matches.allSatisfy(\.settled)
    let unavailable = matches.allSatisfy(ConversationFilter.unknown.includes)
    let site = settled || unavailable ? matches.first { work[$0.id]?.sites.isEmpty == false } : nil
    root = parent
    target = fresh.first ?? busy.first ?? site ?? first
    members = matches
    jobs = matches.flatMap { work[$0.id]?.jobs ?? [] }
    running = matches.filter { $0.status == .running }.count
    updated = matches.compactMap(\.updated).max()
    newFailures = fresh.count
    alerts = busy.reduce(0) { $0 + (work[$1.id]?.alerts ?? 0) }
    sites = matches.flatMap { work[$0.id]?.sites ?? [] }
    if !fresh.isEmpty || !busy.isEmpty || !sites.isEmpty {
      section = .current
    } else if settled {
      section = .settled
    } else if unavailable && jobs.isEmpty {
      section = .unavailable
    } else {
      section = .current
    }
  }

  private var priority: Int {
    if newFailures > 0 { return 0 }
    if alerts > 0 { return 1 }
    if running > 0 { return 2 }
    if siteCount > 0 { return 3 }
    switch section {
    case .current: return 4
    case .unavailable: return 5
    case .settled: return 6
    }
  }

  static func before(_ a: Self, _ b: Self) -> Bool {
    if a.priority != b.priority { return a.priority < b.priority }
    if a.updated != b.updated { return (a.updated ?? .distantPast) > (b.updated ?? .distantPast) }
    return a.id.uuidString < b.id.uuidString
  }

  var summary: String {
    var parts: [String] = []
    if newFailures > 0 {
      parts.append(newFailures == 1 ? "New failure" : "\(newFailures) new failures")
    }
    if members.count == 1 {
      if parts.isEmpty { parts.append(target.label) }
    } else {
      let counts = Dictionary(grouping: members, by: \.status).mapValues(\.count)
      if running > 0 { parts.append("\(running) running") }
      if newFailures == 0, let count = counts[.failed] { parts.append("\(count) failed") }
      if let count = counts[.interrupted] { parts.append("\(count) interrupted") }
      if let count = counts[.unknown] { parts.append("\(count) unknown") }
      if let count = counts[.archived] { parts.append("\(count) archived") }
      if parts.isEmpty { parts.append(target.label) }
      if parts.count == 1 && alerts == 0 && siteCount == 0 {
        parts.insert("\(members.count) threads", at: 0)
      }
    }
    if alerts > 0 { parts.append("\(alerts) activity alert\(alerts == 1 ? "" : "s")") }
    return parts.joined(separator: " · ")
  }

  static func families(_ entries: [CodexSession]) -> [[CodexSession]] {
    let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var roots: [UUID: CodexSession] = [:]
    var buckets: [UUID: [CodexSession]] = [:]
    for session in byID.values {
      var root = session
      var path = Set<UUID>()
      while let id = root.parent, let parent = byID[id],
        parent.host == root.host || root.host == nil
      {
        if let known = roots[root.id] {
          root = known
          break
        }
        guard path.insert(root.id).inserted else {
          // A cyclic chain is no evidence for placing the thread under somebody else.
          path.removeAll()
          root = session
          break
        }
        root = parent
      }
      for id in path { roots[id] = root }
      if buckets[root.id] == nil { buckets[root.id] = [root] }
      if root.id != session.id { buckets[root.id]?.append(session) }
    }
    return buckets.values.map { members in
      let children = members.dropFirst().sorted { a, b in
        if (a.status == .running) != (b.status == .running) { return a.status == .running }
        return (a.updated ?? .distantPast, a.id.uuidString) > (
          b.updated ?? .distantPast, b.id.uuidString
        )
      }
      return [members[0]] + children
    }
  }
}

/// Match Previews at port granularity. A browser on one inferred port cannot confirm its siblings.
struct SessionSite {
  let job: Workload
  let port: Int

  static func previews(for job: Workload, observed: [Identity: Set<Int>]) -> [Self] {
    job.pagePorts.compactMap { port in
      guard !job.inferredPage(port: port) || observed[job.id]?.contains(port) == true else {
        return nil
      }
      return Self(job: job, port: port)
    }
  }

  func title(project: String) -> String {
    let kind = job.jobTitle
    let name = kind.isEmpty || kind == project ? project : "\(project) · \(kind)"
    return "\(name) · :\(String(port))"
  }
}

/// Only a matching host may contribute attached helpers. Explicitly tagged jobs can outlive it.
struct ConversationWork {
  var helpers: [Helper] = []
  var jobs: [Workload] = []
  var alerts = 0
  var sites: [SessionSite] = []

  static func linked(
    to threads: [CodexSession], in rows: [Workload], observed: [Identity: Set<Int>] = [:]
  ) -> [UUID: Self] {
    guard !threads.isEmpty else { return [:] }
    let ids = Set(threads.map(\.id))
    let hosts = Dictionary(
      uniqueKeysWithValues: threads.compactMap { thread in
        thread.host.map { (thread.id, $0) }
      })
    let hostIDs = Set(hosts.values)
    var result: [UUID: Self] = [:]
    for row in rows {
      if row.sharedHost && hostIDs.contains(row.id) {
        for helper in row.helpers {
          guard let id = helper.threadID, hosts[id] == row.id else { continue }
          result[id, default: Self()].helpers.append(helper)
          if helper.warning != nil { result[id, default: Self()].alerts += 1 }
        }
      } else if row.section == .servers || row.section == .commands || row.section == .background,
        let id = row.threadID, ids.contains(id)
      {
        result[id, default: Self()].jobs.append(row)
        result[id, default: Self()].sites += SessionSite.previews(for: row, observed: observed)
        if row.sessionWarning != nil || row.threads?.busy == true {
          result[id, default: Self()].alerts += 1
        }
      }
    }
    return result
  }
}

extension Store {
  var activeHosts: [Identity] {
    all.filter { $0.sharedHost && $0.name == "Codex app server" }.map(\.id).sorted {
      $0.pid < $1.pid
    }
  }

  var activeJobOwners: [UUID: Set<Identity>] {
    var owners: [UUID: Set<Identity>] = [:]
    for row in all
    where row.section == .servers || row.section == .commands || row.section == .background {
      if let id = row.threadID { owners[id, default: []].insert(row.id) }
    }
    return owners
  }

  func loadConversations(force: Bool = false) {
    guard showConversations, visible || readouts.contains(.agents) else { return }
    let hosts = activeHosts
    let jobs = activeJobOwners
    if !force,
      sessionHosts == hosts && sessionJobs == jobs && Date().timeIntervalSince(sessionCheck) < 10
    {
      return
    }
    sessionHosts = hosts
    sessionJobs = jobs
    sessionCheck = Date()
    sessionTask?.cancel()
    if hosts.isEmpty && jobs.isEmpty {
      updateConversations([])
      return
    }
    sessionTask = Task { [weak self] in
      guard !Task.isCancelled else { return }
      let lookup = Task.detached(priority: .utility) {
        CodexSessions.read(hosts: hosts, jobs: Set(jobs.keys))
      }
      let fresh = await withTaskCancellationHandler {
        await lookup.value
      } onCancel: {
        lookup.cancel()
      }
      guard !Task.isCancelled, let self, self.showConversations, self.activeHosts == hosts,
        self.activeJobOwners == jobs
      else {
        return
      }
      self.updateConversations(fresh)
    }
  }

  func updateConversations(_ records: [CodexSession]) {
    var seen = Set<UUID>()
    let unique = records.filter { seen.insert($0.id).inserted }
    let oldJobs = lastConversationJobs
    let liveJobs = unique.isEmpty ? [:] : activeJobOwners
    lastConversationJobs = liveJobs
    if threads != unique {
      let previous = Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) })
      var failures = Set<UUID>()
      for item in unique where item.status == .failed && !item.archived {
        guard let old = previous[item.id], !old.archived else { continue }
        let sameHost = old.host != nil && old.host == item.host
        let retained =
          (item.host == nil || old.host == nil)
          && oldJobs[item.id]?.isDisjoint(with: liveJobs[item.id] ?? []) == false
        guard sameHost || retained else { continue }
        // Opening the panel or recovering metadata must not resurrect old failures.
        let current: Bool
        if let before = old.turnOrdinal, let after = item.turnOrdinal {
          current = after >= before
        } else {
          current = (item.updated ?? .distantPast) >= (old.updated ?? .distantPast)
        }
        if current && (old.status == .running || unseenThreadFailures.contains(item.id)) {
          failures.insert(item.id)
        }
      }
      if visible, inspecting == nil, let id = focusedThread ?? inspectingThread {
        failures.remove(id)
      }
      if unseenThreadFailures != failures { unseenThreadFailures = failures }
      conversationWorkCache = nil
      threads = unique
    }
    if let id = inspectingThread, !seen.contains(id) { inspectingThread = nil }
    if let focus = focusedThread, focus != inspectingThread {
      let family = ConversationGroup.families(unique).first { family in
        family.contains { $0.id == inspectingThread }
      }
      if family?.contains(where: { $0.id == focus }) != true { focusedThread = inspectingThread }
    }
    clearHiddenThreadSelection()
  }

  var showConversationSection: Bool {
    guard page == .sessions, showConversations else { return false }
    return threadFilter != .all || filter == "Codex" || (filter == nil && !threads.isEmpty)
  }

  var observedSessionPorts: [Identity: Set<Int>] {
    var ports: [Identity: Set<Int>] = [:]
    for site in scan?.sites ?? [] where !site.browsers.isEmpty {
      ports[site.owner, default: []].insert(site.port)
    }
    return ports
  }

  // One pass over the process tree for a given scan and set of held thread IDs. Do not
  // rebuild helper families while typing, moving the selection or changing filters.
  var conversationWork: [UUID: ConversationWork] {
    guard showConversations, !threads.isEmpty else { return [:] }
    let stamp = scan?.date
    if let cached = conversationWorkCache, cached.date == stamp { return cached.work }
    let work = ConversationWork.linked(to: threads, in: all, observed: observedSessionPorts)
    conversationWorkCache = (stamp, work)
    return work
  }

  var conversationGroups: [ConversationGroup] {
    guard showConversationSection, filter == nil || filter == "Codex" else { return [] }
    let terms = search.lowercased().split(whereSeparator: \.isWhitespace)
    let work = conversationWork
    let failures = unseenThreadFailures
    return ConversationGroup.families(threads).compactMap { family in
      ConversationGroup(
        family: family, work: work, failures: failures, filter: threadFilter, terms: terms)
    }.sorted(by: ConversationGroup.before)
  }
  func thread(_ id: UUID) -> CodexSession? { threads.first { $0.id == id } }
  func linkedConversation(for job: Workload) -> CodexSession? {
    guard showConversations, let id = job.threadID,
      conversationWork[id]?.jobs.contains(where: { $0.id == job.id }) == true
    else { return nil }
    return thread(id)
  }
  var conversation: CodexSession? { inspectingThread.flatMap(thread) }
  var visibleConversations: [CodexSession] {
    guard !collapsed.contains("threads") || !search.isEmpty else { return [] }
    return conversationGroups.filter(showsConversation).map(\.target)
  }
  var foldsConversations: Bool { threadFilter == .all && search.isEmpty }

  func showsConversation(_ group: ConversationGroup) -> Bool {
    guard foldsConversations else { return true }
    switch group.section {
    case .current: return true
    case .unavailable: return expandedUnavailableThreads
    case .settled: return expandedThreads
    }
  }

  func toggleConversationSection(_ section: ConversationGroup.Section) {
    switch section {
    case .current: return
    case .unavailable: expandedUnavailableThreads.toggle()
    case .settled: expandedThreads.toggle()
    }
    clearHiddenThreadSelection()
  }
  private func clearHiddenThreadSelection() {
    if let id = selectedThread, !visibleConversations.contains(where: { $0.id == id }) {
      selectedThread = nil
    }
  }
  func focusConversation(_ thread: CodexSession) {
    focusedThread = thread.id
    if unseenThreadFailures.remove(thread.id) != nil { clearHiddenThreadSelection() }
  }
  func showConversation(_ thread: CodexSession) {
    selected = nil
    inspecting = nil
    armed = nil
    selectedThread =
      conversationGroups.first { group in
        group.members.contains { $0.id == thread.id }
      }?.id
    inspectingThread = thread.id
    focusConversation(thread)
  }
  func moveInSessions(_ delta: Int) {
    let chats = visibleConversations
    let rows = visibleRows
    guard !chats.isEmpty || !rows.isEmpty else { return }
    let index =
      selectedThread.flatMap { id in chats.firstIndex { $0.id == id } }
      ?? rows.firstIndex(where: { $0.id == selected }).map { $0 + chats.count }
      ?? (delta > 0 ? -1 : chats.count + rows.count)
    let next = max(0, min(index + delta, chats.count + rows.count - 1))
    selectedThread = next < chats.count ? chats[next].id : nil
    selected = next < chats.count ? nil : rows[next - chats.count].id
    armed = nil
  }
  func copyConversationLink(_ thread: CodexSession) {
    guard let url = thread.conversationURL else { return }
    copy(url.absoluteString, note: "Copied Codex link.")
  }

  func openChat(_ thread: CodexSession) {
    guard let url = thread.conversationURL, NSWorkspace.shared.open(url)
    else {
      notice = "Codex couldn’t open this conversation."
      return
    }
    if unseenThreadFailures.remove(thread.id) != nil { clearHiddenThreadSelection() }
    (NSApp.delegate as? AppDelegate)?.close(reason: "conversation")
  }

  func claudeLink(for job: Workload) -> ClaudeDesktopLink? {
    guard showConversations, job.section == .agents, let id = job.session?.id else { return nil }
    return claudeLinks[id]
  }

  /// Only worth reading while a Claude Code session is on screen. Unchanged records come from
  /// the reader's cache, but finding them means listing and checking every record, so they are
  /// read again when a session comes or goes, and otherwise every 15 seconds for new titles.
  func loadClaudeLinks() {
    let sessions = Set(all.lazy.filter { $0.section == .agents }.compactMap(\.session?.id))
    guard showConversations, visible, !isHarness, !claudeLoading, !sessions.isEmpty,
      sessions != claudeRead.sessions || Date().timeIntervalSince(claudeRead.date) >= 15
    else { return }
    claudeRead = (Date(), sessions)
    claudeLoading = true
    let reader = claudeReader
    Task { [weak self] in
      let next = await Task.detached(priority: .utility) {
        var updated = reader
        updated.update()
        return updated
      }.value
      guard let self else { return }
      self.claudeLoading = false
      guard self.showConversations else { return }
      self.claudeReader = next
      if self.claudeLinks != next.links { self.claudeLinks = next.links }
    }
  }

  func openClaude(_ link: ClaudeDesktopLink) {
    guard let url = link.url, NSWorkspace.shared.open(url) else {
      notice = "Claude couldn’t open this session."
      return
    }
    (NSApp.delegate as? AppDelegate)?.close(reason: "conversation")
  }
}

extension AgentSession {
  var statusLabel: String {
    switch status {
    case "busy": "Working"
    case "idle": "Idle"
    case let status?: status
    case nil: "Status unavailable"
    }
  }
}

struct Conversations: View {
  @Bindable var store: Store
  let groups: [ConversationGroup]
  var body: some View {
    let open = !store.collapsed.contains("threads") || !store.search.isEmpty
    let visible = groups.filter(store.showsConversation)
    let matching = groups.reduce(0) { $0 + $1.members.count }
    let running = groups.reduce(0) { $0 + $1.running }
    let failed = groups.reduce(0) { $0 + $1.newFailures }
    let report =
      "\(running) in progress"
      + (failed > 0 ? " · \(failed) new failure\(failed == 1 ? "" : "s")" : "")
    HStack(spacing: 5) {
      Button {
        guard store.search.isEmpty else { return }
        store.toggle("threads")
        store.selectedThread = nil
      } label: {
        HStack(spacing: 6) {
          if store.search.isEmpty {
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
              .rotationEffect(.degrees(open ? 90 : 0))
          }
          Text("Codex").font(.system(size: 12, weight: .semibold))
          Text("\(matching) thread\(matching == 1 ? "" : "s")").monospacedDigit()
          Spacer(minLength: 4)
          Text(store.threadFilter == .all ? report : store.threadFilter.rawValue)
        }.contentShape(.rect)
      }.buttonStyle(.plain).allowsHitTesting(store.search.isEmpty)
      Menu {
        Picker(
          "Latest turn",
          selection: Binding(
            get: { store.threadFilter },
            set: {
              store.threadFilter = $0
              store.collapsed.remove("threads")
            }
          )
        ) {
          ForEach(ConversationFilter.allCases, id: \.self) { mode in
            Text("\(mode.rawValue)  \(store.threads.filter(mode.includes).count)").tag(mode)
          }
        }
        Divider()
        Text("Threads linked to a running host or tagged job")
      } label: {
        Image(
          systemName: store.threadFilter == .all
            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
        )
        .font(.system(size: 14)).frame(width: 22, height: 25)
      }.menuButton("Filter Codex by latest turn")
    }.font(.system(size: 11)).foregroundStyle(.primary.opacity(0.75)).frame(height: 28).padding(
      .horizontal, 10
    )
    .onChange(of: visible.map(\.id)) { _, ids in
      if let id = store.selectedThread, !ids.contains(id) { store.selectedThread = nil }
    }
    if open {
      if store.foldsConversations {
        rows(visible.filter { $0.section == .current })
        disclosure(
          .unavailable, title: "Status unavailable", expanded: store.expandedUnavailableThreads)
        disclosure(.settled, title: "Settled", expanded: store.expandedThreads)
      } else {
        rows(visible)
      }
      if groups.isEmpty {
        HStack {
          Text("No matching Codex conversations").foregroundStyle(.secondary)
          Spacer()
          if !store.search.isEmpty || store.threadFilter != .all || store.filter != nil {
            Button("Clear Filters") {
              store.search = ""
              store.threadFilter = .all
              store.filter = nil
            }.buttonStyle(.link)
          }
        }.font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 7)
      }
    }
  }

  private func rows(_ entries: [ConversationGroup]) -> some View {
    ForEach(entries) { group in
      ConversationRow(store: store, group: group).id(group.id)
    }
  }

  @ViewBuilder private func disclosure(
    _ section: ConversationGroup.Section, title: String, expanded: Bool
  ) -> some View {
    let entries = groups.filter { $0.section == section }
    if !entries.isEmpty {
      Button {
        store.toggleConversationSection(section)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            .rotationEffect(.degrees(expanded ? 90 : 0))
          Text(title).fontWeight(.medium)
          Text("\(entries.count) conversation\(entries.count == 1 ? "" : "s")")
            .monospacedDigit().foregroundStyle(.secondary)
          Spacer()
        }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 27).contentShape(.rect)
      }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
      if expanded { rows(entries) }
    }
  }
}

private struct ConversationRow: View {
  let store: Store
  let group: ConversationGroup
  @State private var hovering = false

  private var context: String {
    let root = group.root
    if root.id != group.target.id { return root.name }
    let jobs = group.jobs
    let projects = Set(jobs.map(\.projectKey).filter { $0.hasPrefix("/") })
    if projects.count > 1 { return "\(projects.count) projects" }
    if let path = projects.first, path != root.directory {
      if let job = jobs.first(where: { $0.projectKey == path && $0.projectDirectory != nil }) {
        return job.name
      }
      return URL(fileURLWithPath: path).lastPathComponent
    }
    let folder = root.folder
    if root.name == folder || root.name.hasPrefix(folder + " · ") { return "" }
    return folder
  }

  var body: some View {
    let target = group.target
    let subtitle = context
    let live = group.running
    let warning = group.newFailures > 0 || group.alerts > 0 || store.threadFilter == .failed
    let symbol =
      warning
      ? "exclamationmark.triangle"
      : live > 0 ? "waveform" : target.symbol
    HStack(spacing: 8) {
      Button {
        store.showConversation(target)
      } label: {
        HStack(spacing: 9) {
          Image(systemName: symbol).font(.system(size: 15, weight: .medium))
            .foregroundStyle(
              warning ? Color.orange : live > 0 ? Color.accentColor : Color.secondary
            )
            .frame(width: 32, height: 32).background(.fill.quaternary, in: .circle)
          VStack(alignment: .leading, spacing: 3) {
            Text(target.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            HStack(spacing: 5) {
              if !subtitle.isEmpty {
                Text(subtitle).truncationMode(.middle).help(subtitle)
                Text("·")
              }
              Text(group.summary).layoutPriority(1)
            }.font(.system(size: 11)).lineLimit(1).foregroundStyle(.primary.opacity(0.72))
          }
          Spacer(minLength: 1)
          if let updated = group.updated, group.siteCount == 0 {
            Text(updated.formatted(.relative(presentation: .named, unitsStyle: .narrow)))
              .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
          }
        }.contentShape(.rect)
      }.buttonStyle(.plain)
      if !group.sites.isEmpty { JobPreview(store: store, sites: group.sites) }
      Button {
        store.openChat(target)
      } label: {
        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .medium)).frame(
          width: 23, height: 23)
      }.buttonStyle(.plain).help("Open in Codex").accessibilityLabel("Open \(target.name) in Codex")
    }
    .padding(.horizontal, 9).frame(height: 47)
    .background(
      store.selectedThread == group.id
        ? Color.accentColor.opacity(0.16) : hovering ? Color.primary.opacity(0.06) : .clear,
      in: .rect(cornerRadius: 11)
    )
    .onHover { hovering = $0 && !store.scrolling }
    .contextMenu {
      Button("Open in Codex") { store.openChat(target) }
      if !target.directory.isEmpty {
        Button("Open Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: target.directory)) }
      }
      Button("Copy Codex Link") { store.copyConversationLink(target) }
      Button("Copy Thread ID") { store.copy(target.id.uuidString.lowercased()) }
    }
  }
}

private struct JobPreview: View {
  let store: Store
  let sites: [SessionSite]

  var body: some View {
    if sites.count == 1, let site = sites.first {
      let job = site.job
      let port = site.port
      Button {
        store.openSite(job, port: port, inBrowser: false)
      } label: {
        Label(":\(String(port))", systemImage: "macwindow").monospacedDigit()
      }.controlSize(.small).fixedSize()
        .help("Preview \(store.name(job)) on port \(String(port)) in WebKit")
        .accessibilityLabel("Preview \(store.name(job)) on port \(String(port))")
    } else if !sites.isEmpty {
      Menu {
        ForEach(sites.indices, id: \.self) { i in
          let site = sites[i]
          Button(site.title(project: store.name(site.job))) {
            store.openSite(site.job, port: site.port, inBrowser: false)
          }
        }
      } label: {
        Label("\(sites.count) sites", systemImage: "macwindow")
      }.controlSize(.small).fixedSize().help("Preview a local site in WebKit")
    }
  }
}

struct LinkedJobRow: View {
  let store: Store
  let job: Workload

  var body: some View {
    HStack {
      Button {
        store.select(job)
      } label: {
        HStack(spacing: 9) {
          Tile(w: job)
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
              Text(job.jobTitle).fontWeight(.medium).lineLimit(1)
              if job.name != job.jobTitle {
                Text(job.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
              }
            }
            Text(job.sessionWarning ?? "\(memoryText(job.memory)) · PID \(String(job.root.pid))")
              .foregroundStyle(.secondary).font(.system(size: 11))
          }
          Spacer(minLength: 0)
        }.contentShape(.rect)
      }.buttonStyle(.plain)
      JobPreview(
        store: store,
        sites: SessionSite.previews(
          for: job, observed: store.observedSessionPorts))
    }
  }
}

struct ThreadDetail: View {
  let store: Store
  let root: CodexSession
  @State private var expanded = Set<Identity>()

  var body: some View {
    let members =
      ConversationGroup.families(store.threads).first { family in
        family.contains { $0.id == root.id }
      } ?? [root]
    let thread = store.focusedThread.flatMap { id in members.first { $0.id == id } } ?? root
    let owner = thread.host.flatMap(store.workload)
    let linked = store.conversationWork[thread.id] ?? ConversationWork()
    let helpers = linked.helpers
    let jobs = linked.jobs
    let stillBusy = linked.alerts

    VStack(spacing: 0) {
      HStack(spacing: 11) {
        Button {
          store.back()
        } label: {
          Image(systemName: "chevron.left").frame(width: 19, height: 22)
        }
        .buttonStyle(.borderless).help("Back · Esc").accessibilityLabel("Back")
        if let owner { Tile(w: owner) }
        VStack(alignment: .leading, spacing: 2) {
          Text(thread.name).font(.system(size: 14, weight: .semibold)).lineLimit(2)
          Text(thread.contextLabel)
            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
        Button {
          store.copyConversationLink(thread)
        } label: {
          Image(systemName: "link").frame(width: 20, height: 22)
        }.buttonStyle(.plain).help("Copy Codex link").accessibilityLabel("Copy Codex link")
        Button {
          store.copy(thread.id.uuidString.lowercased(), note: "Copied thread ID.")
        } label: {
          Image(systemName: "doc.on.doc")
        }.buttonStyle(.plain).help("Copy thread ID").accessibilityLabel("Copy thread ID")
      }.padding(.horizontal, 16).padding(.vertical, 14)
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 11) {
          HStack {
            Label(thread.turnLabel, systemImage: thread.symbol).fontWeight(.medium).foregroundStyle(
              thread.tint)
            Spacer()
            if let date = thread.updated {
              Text(date.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                .help(date.formatted())
            }
          }
          if !thread.directory.isEmpty {
            Button {
              NSWorkspace.shared.open(URL(fileURLWithPath: thread.directory))
            } label: {
              Label(
                (thread.directory as NSString).abbreviatingWithTildeInPath, systemImage: "folder"
              )
              .lineLimit(1).truncationMode(.head)
            }.buttonStyle(.link).help(thread.directory)
          }
          if thread.host == nil {
            Label(
              "A running job links to this conversation. No active Codex writer was found.",
              systemImage: "link"
            ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          if thread.settled && stillBusy > 0 {
            Label(
              stillBusy == 1
                ? "One linked job or helper has an activity alert."
                : "\(stillBusy) linked jobs or helpers have activity alerts.",
              systemImage: "exclamationmark.triangle.fill"
            ).foregroundStyle(.orange)
          }
          if !jobs.isEmpty {
            Divider()
            Text("Linked jobs  \(jobs.count)").fontWeight(.semibold)
            ForEach(jobs) { job in
              LinkedJobRow(store: store, job: job)
            }
          }
          if !helpers.isEmpty, let owner {
            Divider()
            HStack {
              Text("Linked helpers  \(helpers.count)").fontWeight(.semibold)
              Spacer()
              Text(memoryText(helpers.reduce(0) { $0 + $1.memory })).foregroundStyle(.secondary)
            }
            ForEach(helpers) { helper in
              DisclosureGroup(
                isExpanded: Binding(
                  get: { expanded.contains(helper.id) },
                  set: {
                    if $0 { expanded.insert(helper.id) } else { expanded.remove(helper.id) }
                  })
              ) {
                ForEach(helper.members, id: \.identity) {
                  ProcessLine(store: store, w: owner, p: $0)
                }
              } label: {
                HStack {
                  Text(helper.title).lineLimit(1)
                  Spacer()
                  if let alert = helper.warning {
                    Text(alert).foregroundStyle(.orange)
                  } else if helper.quiet {
                    Text("Low CPU").foregroundStyle(.secondary)
                  }
                  Text(memoryText(helper.memory)).monospacedDigit()
                }
              }
            }
          }
          if let owner {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
              if helpers.isEmpty && jobs.isEmpty {
                Text("No jobs or helpers linked to this thread.").fontWeight(.medium)
              }
              Button {
                store.select(owner)
              } label: {
                Label("Inspect shared host · PID \(String(owner.root.pid))", systemImage: "lock")
              }.buttonStyle(.link)
            }
          }
          if members.count > 1 {
            Divider()
            Text("Conversation and subagents  \(members.count)").fontWeight(.semibold)
            ForEach(members) { item in
              Button {
                store.focusConversation(item)
              } label: {
                HStack(spacing: 9) {
                  Image(systemName: item.symbol).frame(width: 16).foregroundStyle(item.tint)
                  Text(item.name).lineLimit(1).fontWeight(
                    thread.id == item.id ? .semibold : .regular
                  )
                  .help(item.contextLabel)
                  if let role = item.roleLabel, role != item.name {
                    Text(role).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                  }
                  Spacer(minLength: 2)
                  Text(item.label).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                  if thread.id == item.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }.contentShape(.rect).padding(.vertical, 3)
              }.buttonStyle(.plain)
            }
          }
        }.font(.system(size: 12)).padding(18)
      }.id(thread.id)
        .onScrollPhaseChange { _, phase in store.scrolling = phase.isScrolling }
        .onChange(of: thread.id, initial: true) {
          let terms = store.search.lowercased().split(whereSeparator: \.isWhitespace)
          expanded = Set(
            helpers.filter { helper in terms.contains(where: helper.matches) }.map(\.id))
          store.scrolling = false
        }
      Divider()
      HStack {
        Label("Inspect only", systemImage: "lock.fill").font(.system(size: 11)).foregroundStyle(
          .secondary)
        Spacer()
        Button("Open in Codex", systemImage: "arrow.up.right") { store.openChat(thread) }
          .buttonStyle(.borderedProminent)
      }.padding(.horizontal, 16).frame(height: 55)
    }.onDisappear { store.scrolling = false }
  }
}
