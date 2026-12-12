#if DEBUG
  import BollardCore
  import Foundation

  /// Synthetic metadata only. Never opens a URL, samples a live process, or sends a signal.
  @MainActor func conversationChecks() throws {
    let store = Store()
    store.page = .sessions
    store.collapsed = []
    let host = Proc(
      pid: 912001, parent: 1, path: "/opt/tools/codex", args: ["codex", "app-server"])
    let other = Identity(pid: host.pid, start: 2, unique: 812, version: 2)
    let parent = CodexSession(
      id: UUID(), host: host.identity, name: "Atlas", directory: "/tmp/Atlas", status: .completed)
    let childID = UUID()
    func child(_ status: CodexSession.Status, _ time: TimeInterval, owner: Identity? = nil)
      -> CodexSession
    {
      CodexSession(
        id: childID, host: owner ?? host.identity, parent: parent.id, name: "Lou",
        role: "visual_reviewer", directory: parent.directory, status: status,
        updated: Date(timeIntervalSince1970: time))
    }
    let completed = child(.completed, 1)
    let running = child(.running, 2)
    let failed = child(.failed, 3)
    let check = UIGates.check
    let foreignChild = child(.completed, 2, owner: other)
    let retainedLeaf = CodexSession(
      id: UUID(), host: nil, parent: childID, name: "Rook", directory: "/tmp/Atlas")
    for order in [
      [parent, foreignChild, retainedLeaf], [retainedLeaf, foreignChild, parent],
      [foreignChild, parent, retainedLeaf],
    ] {
      let groups = ConversationGroup.families(order)
      try check(
        groups.count == 2
          && groups.contains { $0 == [foreignChild, retainedLeaf] }
          && groups.contains { $0 == [parent] },
        "a retained grandchild cannot cross a known host boundary", #line)
    }

    store.updateConversations([parent, failed])
    try check(
      store.visibleConversations.isEmpty && store.unseenThreadFailures.isEmpty,
      "loading settled history does not promote existing failures", #line)
    store.updateConversations([parent, child(.unknown, 3)])
    store.updateConversations([parent, failed])
    try check(
      store.visibleConversations.isEmpty, "recovering missing metadata does not replay a failure",
      #line)
    store.updateConversations([parent, running])
    store.updateConversations([parent, child(.failed, 3, owner: other)])
    try check(
      store.visibleConversations.isEmpty && store.conversationGroups.count == 2,
      "different process generations cannot establish lineage or a new failure", #line)
    store.updateConversations([parent, running])
    store.updateConversations([parent, failed])
    try check(
      store.visibleConversations == [failed] && store.conversationGroups.first?.newFailures == 1,
      "a verified new failure keeps the family visible and targets the failed child", #line)
    store.moveInSessions(1)
    try check(
      store.selectedThread == childID, "keyboard selection follows the visible child", #line)
    store.activate()
    try check(
      store.conversation == failed && store.focusedThread == childID
        && store.unseenThreadFailures.isEmpty,
      "inspecting a new failure acknowledges that child", #line)
    store.back()
    store.updateConversations([parent, child(.failed, 4)])
    try check(
      store.visibleConversations.isEmpty && store.selectedThread == nil,
      "acknowledged failure stays quiet after metadata changes", #line)
    store.threadFilter = .failed
    store.search = "Atlas visual reviewer"
    let match = store.conversationGroups.first
    try check(
      match?.root == parent && match?.members.map(\.id) == [childID] && match?.target.id == childID,
      "a role and status filter retain parent context without inflating the result count", #line)
    store.activate()
    try check(
      store.conversation?.conversationURL?.absoluteString == "codex://threads/"
        + childID.uuidString.lowercased(),
      "Return and Copy Link resolve the matching native thread", #line)
    store.focusConversation(parent)
    try check(
      store.focusedThread.flatMap(store.thread)?.conversationURL == parent.conversationURL,
      "choosing a family member retargets the native link", #line)
    store.back()
    store.search = "no such role"
    store.updateConversations([])
    try check(
      store.conversationGroups.isEmpty && store.showConversationSection,
      "an empty filter remains reachable when the last thread disappears", #line)
    store.search = ""
    store.threadFilter = .all

    let unavailable = child(.unknown, 5)
    let archived = CodexSession(
      id: UUID(), host: host.identity, name: "Old project",
      directory: "/tmp/Old", status: .archived, archived: true)
    store.updateConversations([unavailable, archived])
    try check(
      store.visibleConversations.isEmpty
        && store.conversationGroups.allSatisfy { $0.section == .unavailable },
      "unavailable and archived records without turns fold separately from settled work", #line)
    store.toggleConversationSection(.settled)
    try check(
      store.visibleConversations.isEmpty,
      "expanding settled work never includes missing turn status", #line)
    store.toggleConversationSection(.settled)
    store.toggleConversationSection(.unavailable)
    store.moveInSessions(1)
    try check(
      store.selectedThread == childID && store.visibleConversations == [unavailable, archived],
      "keyboard selection follows the status disclosure and its visible ordering", #line)
    store.toggleConversationSection(.unavailable)
    try check(
      store.selectedThread == nil, "folding unavailable records clears their keyboard focus", #line)
    store.search = "visual reviewer"
    try check(
      store.visibleConversations == [unavailable], "search reveals matching unavailable records",
      #line)
    store.search = ""
    store.threadFilter = .unknown
    try check(
      store.visibleConversations == [unavailable, archived],
      "the explicit unavailable filter reveals all matching records", #line)
    store.threadFilter = .settled
    try check(
      store.conversationGroups.isEmpty, "missing turn evidence never becomes a settled result",
      #line)
    store.threadFilter = .all
    store.updateConversations([parent, unavailable])
    try check(
      store.conversationGroups.first?.section == .current,
      "mixed families stay visible when a child has no turn evidence", #line)

    var worker = Proc(
      pid: 912002, parent: host.pid, path: "/opt/tools/node", args: ["node", "app.js"])
    worker.codexThread = childID
    let listener = Listener(port: 4455, pid: worker.pid)
    var server = Workload(
      root: worker, members: [worker], excluded: [],
      kind: Kind(name: "Node", icon: "terminal", web: true), name: "Harbor", listeners: [listener],
      provenance: "Codex", origin: "Codex", orphan: false, section: .servers,
      cautions: [], blocked: nil, launchdLabel: nil)
    func scan(_ rows: [Workload], _ time: TimeInterval) {
      store.scan = Scan(
        workloads: rows, listeners: rows.flatMap(\.listeners), count: rows.count,
        duration: 0.01, date: Date(timeIntervalSince1970: time))
    }
    store.updateConversations([parent, completed])
    scan([server], 10)
    try check(
      store.linkedConversation(for: server) == completed, "verified job links back to a thread",
      #line)
    try check(
      store.visibleConversations == [completed] && store.conversationGroups.first?.siteCount == 1,
      "a settled family remains visible while its linked web server is live", #line)
    let liveGroup = store.conversationGroups.first
    let retained = CodexSession(
      id: childID, host: nil, parent: parent.id, name: completed.name,
      directory: completed.directory,
      status: .completed)
    let afterClose = ConversationWork.linked(to: [retained], in: [server])
    try check(
      afterClose[childID]?.sites.map(\.port) == [4455] && retained.host == nil,
      "a verified job keeps its site after the shared writer closes", #line)
    let releasedFailure = CodexSession(
      id: childID, host: nil, parent: parent.id, name: completed.name,
      directory: completed.directory,
      status: .failed, updated: failed.updated)
    store.updateConversations([parent, running])
    store.updateConversations([parent, releasedFailure])
    try check(
      store.unseenThreadFailures == [childID],
      "a verified surviving job preserves a failure as the writer closes", #line)
    store.updateConversations([parent, running])
    store.updateConversations([parent, failed])
    store.updateConversations([parent, releasedFailure])
    try check(
      store.unseenThreadFailures == [childID],
      "an unseen failure is retained after writer release", #line)
    store.updateConversations([parent, running])
    var changed = server
    changed.root.identity = other
    scan([changed], 10.02)
    store.updateConversations([parent, releasedFailure])
    try check(
      store.unseenThreadFailures.isEmpty,
      "another process generation cannot establish job continuity", #line)
    store.updateConversations([parent, completed])
    var pressure = server
    pressure.members[0].threadCount = ThreadCounts.busyThreshold
    pressure.members[0].runnableThreads = ThreadCounts.busyThreshold
    scan([pressure], 10.03)
    try check(
      store.conversationGroups.first?.alerts == 1, "runnable thread pressure appears in Sessions",
      #line)
    scan([server], 10.04)
    try check(
      liveGroup?.summary == "Completed"
        && liveGroup?.sites.first?.title(project: "Harbor")
          == "Harbor · \(server.jobTitle) · :4455",
      "a confirmed preview has one site indicator and the menu distinguishes the job", #line)
    store.search = "Harbor :4455"
    try check(
      store.visibleConversations == [completed], "search finds project and exact preview port",
      #line)
    store.search = ":445"
    try check(
      store.visibleConversations.isEmpty && store.showConversationSection,
      "port search rejects partial matches", #line)
    store.search = ""
    var possible = server
    possible.kind.inferredWeb = true
    possible.listeners.append(Listener(port: 4456, pid: worker.pid))
    scan([possible], 10.1)
    try check(
      store.visibleConversations.isEmpty && store.conversationGroups.first?.siteCount == 0,
      "unobserved inferred listeners cannot promote a settled family", #line)
    let observed = ConversationWork.linked(
      to: [parent, completed], in: [possible],
      observed: [other: [4455], possible.id: [4456]])
    try check(
      observed[childID]?.sites.map(\.port) == [4456],
      "browser evidence confirms only a matching process generation and port", #line)
    store.updateConversations([unavailable])
    try check(
      store.visibleConversations == [unavailable] && store.conversationGroups.first?.siteCount == 0,
      "an actual linked job remains inspectable without claiming it is a web preview", #line)
    store.updateConversations([parent, completed])
    server.members[0].codexThread = nil
    server.root.codexThread = nil
    scan([server], 11)
    try check(
      store.linkedConversation(for: server) == nil, "untagged jobs have no conversation action",
      #line)
    try check(
      store.visibleConversations.isEmpty, "an untagged server cannot keep a family visible", #line)

    var helper = Proc(
      pid: 912003, parent: host.pid, path: "/opt/tools/node", args: ["node", "helper.js"])
    helper.codexThread = childID
    for time in [100.0, 131.0] {
      helper.activity.record(cpu: 60, threads: 2, at: Date(timeIntervalSince1970: time))
    }
    var shared = Workload(
      root: host, members: [host, helper], excluded: [],
      kind: Kind(name: "Codex", icon: "sparkles"), name: "Codex app server", listeners: [],
      provenance: "Codex", origin: "Codex", orphan: false, section: .agents,
      cautions: [], blocked: "Shared host", launchdLabel: nil)
    scan([shared, server], 12)
    for term in ["pid:912003", "912003", "node"] {
      store.search = term
      try check(
        store.visibleConversations == [completed],
        "a linked helper can be found by PID or tool", #line)
    }
    store.search = ""
    try check(
      store.visibleConversations == [completed] && store.conversationGroups.first?.alerts == 1
        && store.conversationGroups.first?.jobs.isEmpty == true,
      "an exact helper alert alone surfaces a settled thread without attributing the untagged site",
      #line)
    store.updateConversations([unavailable])
    try check(
      store.visibleConversations == [unavailable] && store.conversationGroups.first?.alerts == 1,
      "a linked helper alert keeps even a status-unavailable thread visible", #line)
    shared.members[1].codexThread = nil
    scan([shared, server], 13)
    store.search = "pid:912003"
    try check(
      store.visibleConversations.isEmpty, "search does not guess the owner of a shared helper",
      #line)
    store.search = ""
    try check(
      store.visibleConversations.isEmpty, "unattributed busy helpers stay with the host", #line)

    let claude = Proc(pid: 912004, parent: 1, path: "/opt/tools/claude", args: ["claude"])
    var writer = Workload(
      root: claude, members: [claude], excluded: [],
      kind: Kind(name: "Claude Code", icon: "sparkles"), name: "Atlas", listeners: [],
      provenance: "Terminal", origin: "Terminal", orphan: false, section: .agents,
      cautions: [], blocked: nil, launchdLabel: nil)
    let session = DemoSamples.session(id: UUID(), name: "Atlas", date: Date())
    writer.session = session
    store.claudeLinks = [session.id: ClaudeDesktopLink(id: "local_atlas-1", title: "Atlas")!]
    try check(
      store.claudeLink(for: writer)?.url?.absoluteString
        == "claude://code/continue?session=local_atlas-1"
        && session.statusLabel == "Working",
      "a Claude Code session opens in the Claude desktop app", #line)
    server.session = session
    try check(
      store.claudeLink(for: server) == nil, "only the agent itself offers Open in Claude", #line)
    writer.session = DemoSamples.session(id: UUID(), name: "Atlas", date: Date())
    try check(
      store.claudeLink(for: writer) == nil, "an unknown session has no desktop link", #line)
  }
#endif
