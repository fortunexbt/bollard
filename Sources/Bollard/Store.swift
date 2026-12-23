import AppKit
import BollardCore
import Foundation
import ServiceManagement
import SwiftUI

enum WorkloadSort: String, CaseIterable {
  case name = "Name"
  case port = "Port"
  case memory = "Memory"
  case cpu = "CPU"
  case uptime = "Uptime"
}

@MainActor @Observable final class Store {
  @ObservationIgnored private let defaults: UserDefaults? = isHarness ? nil : .standard
  var sort: WorkloadSort {
    didSet { defaults?.set(sort.rawValue, forKey: "sort") }
  }
  var collapsed: Set<String> {
    didSet { defaults?.set(Array(collapsed), forKey: "collapsed.4") }
  }
  var notify: Bool {
    didSet {
      defaults?.set(notify, forKey: "notify")
      if notify { notifier.prepare() }
    }
  }
  var hotkeyEnabled: Bool {
    didSet { defaults?.set(hotkeyEnabled, forKey: "hotkey") }
  }
  /// True until the welcome is dismissed with Get Started or Escape. A click elsewhere only hides
  /// the panel, so the welcome is not lost to a stray click. Version 3 users see it once too.
  var welcoming = false
  func finishWelcome() {
    guard welcoming else { return }
    welcoming = false
    defaults?.set(true, forKey: "welcomed.4")
  }
  private(set) var launchAtLogin = false
  private(set) var loginPending = false
  func readLoginItem() {
    guard !isHarness, !loginPending else { return }
    Task {
      let enabled = await Task.detached(priority: .utility) {
        SMAppService.mainApp.status == .enabled
      }.value
      if !loginPending { launchAtLogin = enabled }
    }
  }
  func setLoginItem(_ enabled: Bool) {
    guard !isHarness, !loginPending else { return }
    loginPending = true
    Task {
      defer {
        loginPending = false
        readLoginItem()
      }
      do {
        let approval = try await Task.detached {
          let service = SMAppService.mainApp
          if enabled { try service.register() } else { try await service.unregister() }
          return service.status == .requiresApproval
        }.value
        if approval { notice = "Allow Bollard under Login Items in System Settings." }
      } catch { self.error = "Launch at login failed. \(error.localizedDescription)" }
    }
  }
  /// What the menu bar item shows beside the icon.
  var readouts: Set<Readout> {
    didSet { defaults?.set(readouts.map(\.rawValue), forKey: "readouts") }
  }
  /// Recent whole-Mac samples, as the panel's graphs show them.
  var samples: [SystemSample] = []
  var system: SystemSample? { samples.last }
  /// The newest sample, for the menu bar readouts alone. Publishing `samples` for them made the
  /// closed panel redraw every two seconds, which cost about 120 MB of graphics memory.
  var latest: SystemSample?
  /// The sampler keeps running while nothing shows it, so opening the panel finds full graphs.
  /// Those samples wait here instead of invalidating views no one can see.
  @ObservationIgnored private var unpublished: [SystemSample] = []
  /// Half an hour at one sample every 2 seconds: enough for the widest panel's graphs.
  private static let kept = 900
  func record(_ sample: SystemSample, publish: Bool = true) {
    unpublished.append(sample)
    if unpublished.count > Self.kept { unpublished.removeFirst(unpublished.count - Self.kept) }
    if publish { publishSamples() }
  }
  func publishSamples() {
    if samples != unpublished { samples = unpublished }
  }
  func binding(_ readout: Readout) -> Bool { readouts.contains(readout) }
  func set(_ readout: Readout, _ on: Bool) {
    if on { readouts.insert(readout) } else { readouts.remove(readout) }
  }
  var notice: String?
  var search = "" { didSet { if search != oldValue { resetSelection() } } }
  var page: Page = .activity {
    didSet {
      guard page != oldValue else { return }
      scrolling = false
      if page == .previews {
        refreshShelf += 1
        refreshCaptures += 1
      }
      if page == .sessions { loadConversations() } else { threadFilter = .all }
      metric = nil
      filter = nil
      search = ""
      resetSelection()
    }
  }
  var metric: Metric? {
    didSet {
      if metric == nil || metric == .network { byProcess = false }
      if metric != oldValue { readings = [] }
      resetSelection()
    }
  }
  var byProcess = false {
    didSet {
      if byProcess == oldValue { return }
      filter = nil
      readings = []
      readingsError = nil
      scrolling = false
      resetSelection()
    }
  }
  var readings: [ProcessReading] = []
  var refreshReadings = 0
  var processFocus: Identity?
  var processDetails: Identity?
  var readingsError: String?
  var inspecting: Identity?
  var trail: [Identity] = []
  var threads: [CodexSession] = []
  var unseenThreadFailures = Set<UUID>()
  @ObservationIgnored var conversationWorkCache: (date: Date?, work: [UUID: ConversationWork])?
  var expandedThreads = false
  var expandedUnavailableThreads = false
  var threadFilter: ConversationFilter = .all {
    didSet { if threadFilter != oldValue { resetSelection() } }
  }
  var inspectingThread: UUID?
  var selectedThread: UUID?
  var focusedThread: UUID?
  var showConversations: Bool {
    didSet {
      guard showConversations != oldValue else { return }
      defaults?.set(showConversations, forKey: "showConversations")
      if !showConversations {
        sessionTask?.cancel()
        updateConversations([])
        agentReader = AgentActivity()
        agentVisits = []
        agentShots = []
        claudeReader = ClaudeDesktopSessions()
        claudeRead = (.distantPast, [])
        claudeLinks = [:]
        if var hidden = scan {
          hidden.clearConversationDetails()
          scan = hidden
        }
        threadFilter = .all
        resetSelection()
      } else {
        loadConversations(force: true)
      }
      refresh()
    }
  }
  @ObservationIgnored var sessionTask: Task<Void, Never>?
  @ObservationIgnored var sessionCheck = Date.distantPast
  @ObservationIgnored var sessionHosts: [Identity] = []
  @ObservationIgnored var sessionJobs: [UUID: Set<Identity>] = [:]
  @ObservationIgnored var lastConversationJobs: [UUID: Set<Identity>] = [:]
  var previewSelection: String?
  var shelf: [SharedPreview] = []
  @ObservationIgnored private var lastCaptureRefresh = Date.distantPast
  var refreshShelf = 0
  var refreshCaptures = 0
  var captures: [ProjectCapture] = []
  @ObservationIgnored var agentReader = AgentActivity()
  var agentVisits: [AgentVisit] = []
  var agentShots: [AgentShot] = []
  @ObservationIgnored var claudeReader = ClaudeDesktopSessions()
  @ObservationIgnored var claudeLoading = false
  /// When the Claude desktop app's records were last read, and for which sessions.
  @ObservationIgnored var claudeRead: (date: Date, sessions: Set<UUID>) = (.distantPast, [])
  /// Claude Code CLI session IDs the Claude desktop app can reopen.
  var claudeLinks: [UUID: ClaudeDesktopLink] = [:]
  var showCaptures: Bool {
    didSet {
      defaults?.set(showCaptures, forKey: "showCaptures")
      refreshCaptures += 1
      if !showCaptures { captures = [] }
    }
  }
  var showOtherJobs = false
  var marked: Set<Identity> = []
  var plan: StopPlan?
  var focusRequest = 0
  var scrollRequest = 0
  var showStats: Bool {
    didSet { defaults?.set(showStats, forKey: "showStats") }
  }
  /// Origin filter (Claude Code, Codex, Terminal…); nil shows everything.
  var filter: String? { didSet { resetSelection() } }
  /// The latest scan. While the panel is closed a new one replaces it without telling the views:
  /// laying out a list no one can see cost more than the scan. Opening the panel tells them.
  var scan: Scan? {
    get {
      access(keyPath: \.scan)
      return latestScan
    }
    set {
      if let newValue, latestScan?.date != newValue.date {
        latestSurge = ThreadSurge.latest(in: newValue, keeping: latestSurge)
      } else if newValue == nil {
        latestSurge = nil
      }
      if visible || isHarness {
        withMutation(keyPath: \.scan) { latestScan = newValue }
      } else {
        latestScan = newValue
        scanIsUnseen = true
      }
      scanDate = newValue?.date
    }
  }
  @ObservationIgnored private var latestScan: Scan?
  @ObservationIgnored private var scanIsUnseen = false
  /// Changes with every scan, for the menu bar item, which shows counts while the panel is closed.
  private(set) var scanDate: Date?
  /// Comes from the scan and changes only with it, so views follow it through the scan.
  var threadSurge: ThreadSurge? {
    access(keyPath: \.scan)
    return latestSurge
  }
  @ObservationIgnored private var latestSurge: ThreadSurge?
  @ObservationIgnored var reviewCache:
    (stamp: Date?, pins: Set<String>, reasons: [Identity: String])?
  var error: String?
  var busy = false
  var selected: Identity?
  var renaming: Identity?
  var renameText = ""
  /// Row whose hover button is waiting for its second click, and the signal it will send.
  var armed: (id: Identity, signal: Signal)?
  var pendingAction: (job: Workload, action: JobAction)?
  var acting: Set<Identity> = []
  var messages: [Identity: String] = [:]
  /// Workloads that survived a Stop and now offer Force Quit prominently.
  var lingering: Set<Identity> = []
  /// Counts panel openings, so the search field can take focus each time.
  var opened = 0
  var visible = false {
    didSet {
      guard visible, scanIsUnseen else { return }
      scanIsUnseen = false
      withMutation(keyPath: \.scan) {}
    }
  }
  /// Picture in picture: the panel floats above other windows, on every Space, wherever it was dragged.
  var pinned: Bool {
    didSet { defaults?.set(pinned, forKey: "pinned") }
  }
  /// Where the floating panel's top-left corner was left, in screen points.
  @ObservationIgnored var pinnedCorner: CGPoint? {
    didSet { defaults?.set(pinnedCorner.map { [$0.x, $0.y] }, forKey: "pinnedCorner") }
  }
  /// The panel's size at standard zoom, chosen by dragging its edges.
  var panelSize: CGSize {
    didSet { defaults?.set([panelSize.width, panelSize.height], forKey: "panelSize") }
  }
  /// The tabs in the order you dragged them into.
  var pageOrder: [Page] {
    didSet { defaults?.set(pageOrder.map(\.rawValue), forKey: "pageOrder") }
  }
  /// Whether an edge of the panel is being dragged, so the dock can follow the width live.
  var resizing = false
  /// The section being dragged by its header.
  var draggingSection: String?
  /// Each page's sections in the order you dragged them into, by page.
  var sectionOrder: [String: [String]] {
    didSet { defaults?.set(sectionOrder, forKey: "sectionOrder") }
  }
  var customLayout: Bool {
    !sectionOrder.isEmpty || pageOrder != Page.allCases
      || panelSize != CGSize(width: Theme.width, height: Theme.height)
  }
  func resetLayout() {
    sectionOrder = [:]
    pageOrder = Page.allCases
    panelSize = CGSize(width: Theme.width, height: Theme.height)
  }
  @ObservationIgnored let history = History()
  @ObservationIgnored let notifier = Notifier()
  let updater = Updater()
  func checkForUpdates() {
    Task {
      await updater.check(manual: true)
      switch updater.state {
      case .latest: notice = "Bollard \(version) is the latest version."
      case .failed(let message): error = message
      default: break
      }
    }
  }
  var isQuiet: Bool {
    scan?.workloads.allSatisfy { ($0.section == .system && !$0.isSimulator) || $0.section == .apps }
      == true
      && error == nil
      && history.recent.isEmpty
  }
  @ObservationIgnored private var refreshPending = false
  @ObservationIgnored private var deferredRefresh: Task<Void, Never>?
  @ObservationIgnored var scrolling = false
  @ObservationIgnored var lastMovement = ContinuousClock.now - .seconds(1)
  // Keyboard navigation, the scroll thumb and accessibility actions can move a list
  // without a trackpad phase. Keep re-sorting and graph updates out of those gestures too.
  var moving: Bool {
    visible && (scrolling || lastMovement.duration(to: .now) < .milliseconds(200))
  }
  private func refreshAfterMovement() {
    guard deferredRefresh == nil else { return }
    deferredRefresh = Task { [weak self] in
      while self?.moving == true {
        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
      }
      self?.deferredRefresh = nil
      self?.refresh()
    }
  }
  @ObservationIgnored private var armTimer: Task<Void, Never>?
  @ObservationIgnored private let monitor = ProcessMonitor()
  @ObservationIgnored private var exitRefresh: Task<Void, Never>?
  @ObservationIgnored private var exits: [Identity: DispatchSourceProcess] = [:]
  /// Identities Bollard itself signalled recently, so their exit is not reported as unexpected.
  @ObservationIgnored private var ownStops: [Identity: Date] = [:]

  init() {
    showConversations = defaults?.object(forKey: "showConversations") as? Bool ?? true
    showCaptures = defaults?.object(forKey: "showCaptures") as? Bool ?? !isHarness
    showStats = defaults?.object(forKey: "showStats") as? Bool ?? true
    sort = WorkloadSort(rawValue: defaults?.string(forKey: "sort") ?? "Memory") ?? .memory
    collapsed = Set(
      defaults?.stringArray(forKey: "collapsed.4") ?? [
        "Agent commands", "System & tools", "Recent",
      ])
    readouts = Set(
      (defaults?.stringArray(forKey: "readouts") ?? ["servers"]).compactMap(Readout.init))
    notify = !isHarness && (defaults?.object(forKey: "notify") as? Bool ?? !isPreview)
    hotkeyEnabled = !isHarness && (defaults?.object(forKey: "hotkey") as? Bool ?? true)
    welcoming = !isHarness && defaults?.bool(forKey: "welcomed.4") == false
    pinned = defaults?.bool(forKey: "pinned") ?? false
    if let corner = defaults?.array(forKey: "pinnedCorner") as? [Double], corner.count == 2 {
      pinnedCorner = CGPoint(x: corner[0], y: corner[1])
    }
    let size = defaults?.array(forKey: "panelSize") as? [Double] ?? []
    panelSize =
      size.count == 2
      ? CGSize(width: max(size[0], Theme.minWidth), height: max(size[1], Theme.minHeight))
      : CGSize(width: Theme.width, height: Theme.height)
    let pages = (defaults?.stringArray(forKey: "pageOrder") ?? []).compactMap(Page.init)
    pageOrder = pages + Page.allCases.filter { !pages.contains($0) }
    sectionOrder = defaults?.dictionary(forKey: "sectionOrder") as? [String: [String]] ?? [:]
  }

  // MARK: Rows

  func name(_ w: Workload) -> String { history.displayName(w) }
  func pinned(_ w: Workload) -> Bool { history.isPinned(w) }
  var recent: [RecentServer] {
    history.inactive(in: all)
  }
  func toggle(_ section: String) {
    selected = nil
    armed = nil
    if collapsed.contains(section) { collapsed.remove(section) } else { collapsed.insert(section) }
  }
  func workload(_ id: Identity) -> Workload? { scan?.workloads.first { $0.id == id } }
  var current: Workload? { selected.flatMap(workload) }

  // MARK: Scanning

  func refreshNow() {
    if showsProcesses { refreshReadings += 1 }
    if page == .previews {
      refreshCaptures += 1
      refreshShelf += 1
    }
    sessionCheck = .distantPast
    refresh()
  }

  func refresh() {
    // A new scan redraws every row. While the list is moving that shows up as a dropped frame,
    // so it waits for the scroll to settle.
    guard !moving else {
      refreshAfterMovement()
      return
    }
    deferredRefresh?.cancel()
    deferredRefresh = nil
    guard !busy else {
      refreshPending = true
      return
    }
    busy = true
    Task {
      defer {
        busy = false
        if refreshPending {
          refreshPending = false
          refresh()
        }
      }
      do {
        // Each app's activation policy is a round trip to LaunchServices: about 100 ms in all,
        // which would stall scrolling if it ran on the main thread.
        let (apps, accessories) = await Task.detached(priority: .userInitiated) {
          applicationRoster()
        }.value
        var next = try await monitor.scan(
          sampling: visible, apps: apps,
          titles: showConversations, browserActivity: true)
        if !showConversations { next.clearConversationDetails() }
        for i in next.workloads.indices
        where next.workloads[i].section == .apps && accessories.contains(next.workloads[i].root.pid)
        {
          next.workloads[i].detail = "Menu bar app"
          next.workloads[i].blocked = "Manage this background app from its own menu."
        }
        guard !moving else {
          refreshAfterMovement()
          return
        }
        let previous = scan
        scan = next
        if visible { publishSamples() }
        loadConversations()
        loadClaudeLinks()
        // Setting a value tells the views to redraw even when it's the same one.
        if error != nil { error = nil }
        let ids = Set(next.workloads.map(\.id))
        if let id = selected, !ids.contains(id) { selected = nil }
        if let id = inspecting, !ids.contains(id) { back() }
        if !marked.isEmpty { marked.formIntersection(ids) }
        if let a = armed, !ids.contains(a.id) { armed = nil }
        if let r = renaming, !ids.contains(r) { renaming = nil }
        if !messages.isEmpty { messages = messages.filter { ids.contains($0.key) } }
        if !lingering.isEmpty { lingering.formIntersection(ids) }
        if visible && page == .previews {
          refreshShelf += 1
          if showCaptures && next.date.timeIntervalSince(lastCaptureRefresh) >= 15 {
            lastCaptureRefresh = next.date
            refreshCaptures += 1
          }
        }
        if let previous { reconcile(previous, next) }
        observeExits(next.workloads)
      } catch { self.error = error.localizedDescription }
    }
  }
  /// Records servers that went away and announces starts and unexpected stops.
  private func reconcile(_ previous: Scan, _ next: Scan) {
    let before = Dictionary(uniqueKeysWithValues: previous.workloads.map { ($0.id, $0) })
    let after = Set(next.workloads.map(\.id))
    ownStops = ownStops.filter { Date().timeIntervalSince($0.value) < 30 }
    for (id, w) in before where !after.contains(id) {
      history.remember(w)
      if notify, w.section == .servers, ownStops[id] == nil {
        notifier.post(
          title: "\(name(w)) stopped",
          body:
            "\(w.kind.name) on \(w.ports.map { ":\(String($0))" }.joined(separator: " ")) exited. Started by \(w.origin).",
          id: "stop-\(id.pid)-\(id.start)")
      }
    }
    if notify {
      for w in next.workloads where w.section == .servers && before[w.id] == nil {
        notifier.post(
          title: "\(name(w)) is up",
          body:
            "\(w.kind.name) on \(w.ports.map { ":\(String($0))" }.joined(separator: " ")) · \(w.origin)",
          id: "start-\(w.id.pid)-\(w.id.start)")
      }
    }
  }
  /// On a Mac full of agents something exits every second or two. Scanning for each one kept a
  /// closed panel above 2% of a core, so closed, only an exit the menu bar or a notification
  /// reports is worth an early scan, and exits close together share one.
  private func refreshAfterExit(_ id: Identity) {
    let section = workload(id)?.section
    guard visible || section == .servers || (section == .agents && readouts.contains(.agents)),
      exitRefresh == nil
    else { return }
    let due = (scan?.date ?? .distantPast).addingTimeInterval(visible ? 2 : 5)
    exitRefresh = Task { [weak self] in
      try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
      self?.exitRefresh = nil
      self?.refresh()
    }
  }
  private func observeExits(_ workloads: [Workload]) {
    let live = Set(workloads.map(\.id))
    for id in Set(exits.keys).subtracting(live) { exits.removeValue(forKey: id)?.cancel() }
    for id in live where exits[id] == nil {
      let source = DispatchSource.makeProcessSource(
        identifier: id.pid, eventMask: .exit, queue: .main)
      source.setEventHandler { [weak self] in
        Task { @MainActor in self?.refreshAfterExit(id) }
      }
      exits[id] = source
      source.resume()
    }
  }

  // MARK: Actions

  func bringForward(_ w: Workload) {
    guard w.section == .apps, let app = NSRunningApplication(processIdentifier: w.root.pid),
      Native.generation(w.root.pid) == w.id.version, app.bundleURL?.path == w.root.outerBundle,
      !app.isTerminated
    else {
      notice = "This application has changed."
      refresh()
      return
    }
    guard app.activate() else {
      notice = "No window to bring forward."
      return
    }
    (NSApp.delegate as? AppDelegate)?.close(reason: "activate")
  }

  func arm(_ w: Workload, _ signal: Signal) {
    if page == .review {
      if plan == nil && canMark(w) { prepare([w], signal: signal) }
      return
    }
    guard canControl(w), !acting.contains(w.id), pendingAction == nil else { return }
    if w.section == .agents && inspecting != w.id { select(w) }
    if let a = armed, a.id == w.id, a.signal == signal {
      armed = nil
      act(w, signal)
      return
    }
    armed = (w.id, signal)
    armTimer?.cancel()
    armTimer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled else { return }
      self?.armed = nil
    }
  }
  private func act(_ w: Workload, _ signal: Signal) {
    guard !acting.contains(w.id), canControl(w) else { return }
    ownStops[w.id] = Date()
    if w.section == .apps {
      acting.insert(w.id)
      Task {
        defer {
          acting.remove(w.id)
          refresh()
        }
        do {
          try await Task.detached(priority: .userInitiated) {
            try Policy.validateAppQuit(w, live: Native.snapshot())
          }.value
        } catch {
          notice = error.localizedDescription
          return
        }
        guard let app = NSRunningApplication(processIdentifier: w.root.pid),
          Native.generation(w.root.pid) == w.id.version,
          app.bundleURL?.path == w.root.outerBundle, !app.isTerminated
        else {
          notice = "Application changed. Refresh and try again."
          return
        }
        let ok = signal == .kill ? app.forceTerminate() : app.terminate()
        notice =
          ok
          ? "\(signal == .kill ? "Force quit" : "Asked to quit") \(name(w))."
          : "\(name(w)) refused to quit."
        messages[w.id] = nil
        try? await Task.sleep(for: .seconds(1.5))
      }
      return
    }
    acting.insert(w.id)
    messages[w.id] = nil
    Task {
      defer {
        acting.remove(w.id)
        refresh()
      }
      do {
        let outcome = try await Task.detached(priority: .userInitiated) {
          try Controller.stop(w, signal)
        }.value
        if outcome.done {
          lingering.remove(w.id)
          notice =
            "\(signal == .kill ? "Force quit" : "Stopped") \(name(w)) · \(outcome.signalled.count) process\(outcome.signalled.count == 1 ? "" : "es")."
        } else {
          lingering.insert(w.id)
          let pids = outcome.remaining.map { "\($0.base) \($0.pid)" }.joined(separator: ", ")
          messages[w.id] =
            signal == .kill
            ? "Still present after SIGKILL: \(pids). It may be a zombie waiting for its parent."
            : "Still running after \(Int(signal.grace)) s: \(pids). Force Quit ends it immediately."
          notice = nil
        }
      } catch {
        messages[w.id] = error.localizedDescription
      }
    }
  }
  enum JobAction {
    case process(Proc, Signal)
    case restart
    case unload
    var title: String {
      switch self {
      case .process(let p, let signal): "\(signal.rawValue) PID \(String(p.pid))"
      case .restart: "Restart in Terminal"
      case .unload: "Stop Service"
      }
    }
    var detail: String {
      switch self {
      case .process(let p, _): "Only \(p.comm) will receive the signal."
      case .restart: "Stop this job and run its command again."
      case .unload: "Remove this service from launchd."
      }
    }
  }
  func request(_ action: JobAction, for w: Workload) {
    guard canControl(w), !acting.contains(w.id), w.section != .agents, w.section != .apps else {
      return
    }
    switch action {
    case .process(let p, _):
      guard w.controller == nil, w.members.contains(where: { $0.identity == p.identity }) else {
        return
      }
    case .restart: guard w.restartReason == nil else { return }
    case .unload: guard w.launchdLabel != nil, w.controller == nil else { return }
    }
    select(w)
    pendingAction = (w, action)
  }
  func confirmAction() {
    guard let request = pendingAction else { return }
    pendingAction = nil
    let job = request.job
    guard let live = workload(job.id), inspecting == job.id, !acting.contains(job.id),
      canControl(live), live.root.cwd == job.root.cwd, live.root.args == job.root.args,
      live.section == job.section, job.controller == live.controller,
      job.launchdLabel == live.launchdLabel,
      Set(live.members.map(\.identity)) == Set(job.members.map(\.identity))
    else {
      notice = "This job changed. Review it again."
      return
    }
    switch request.action {
    case .process(let p, let signal): act(p, in: job, signal)
    case .restart: restart(job)
    case .unload: unload(job)
    }
  }
  private func act(_ p: Proc, in w: Workload, _ signal: Signal) {
    guard canControl(w), !acting.contains(w.id), w.section != .agents, w.section != .apps else {
      return
    }
    acting.insert(w.id)
    Task {
      defer {
        acting.remove(w.id)
        refresh()
      }
      do {
        let outcome = try await Task.detached(priority: .userInitiated) {
          try Controller.stop(p, in: w, signal)
        }.value
        messages[w.id] =
          outcome.done
          ? "\(signal.rawValue) sent to \(p.base) \(p.pid); it exited."
          : "\(p.base) \(p.pid) is still running after \(signal.rawValue)."
      } catch { messages[w.id] = error.localizedDescription }
    }
  }
  func confirmPlan() {
    guard let plan else { return }
    self.plan = nil
    let targets = plan.validated(
      in: scan?.workloads ?? [], excluding: acting, pinned: history.containsPin)
    guard targets.count == plan.targets.count, !targets.isEmpty else {
      notice = "The selection changed. Review it again before stopping."
      refresh()
      return
    }
    let signal = plan.signal
    marked = []
    for t in targets {
      ownStops[t.id] = Date()
      messages[t.id] = nil
    }
    acting.formUnion(targets.map(\.id))
    Task {
      defer {
        acting.subtract(targets.map(\.id))
        refresh()
      }
      let results = await Task.detached(priority: .userInitiated) {
        Controller.stopAll(targets, signal, verifyInactivity: true)
      }.value
      var stopped = 0
      for (id, result) in results {
        switch result {
        case .success(let outcome):
          if outcome.done {
            stopped += 1
            lingering.remove(id)
          } else {
            lingering.insert(id)
            messages[id] =
              "Still running: " + outcome.remaining.map { "\($0.pid)" }.joined(separator: ", ")
          }
        case .failure(let error):
          ownStops[id] = nil
          messages[id] = error.message
        }
      }
      let failed = targets.compactMap { messages[$0.id] }.first
      notice = "Stopped \(stopped) of \(targets.count)." + (failed.map { " " + $0 } ?? "")
    }
  }
  private func unload(_ w: Workload) {
    guard w.blocked == nil, !acting.contains(w.id), let label = w.launchdLabel else { return }
    ownStops[w.id] = Date()
    acting.insert(w.id)
    Task {
      defer {
        acting.remove(w.id)
        refresh()
      }
      do {
        try await Task.detached(priority: .userInitiated) { try Controller.stopService(w) }.value
        if let service = w.brewService {
          notice = "brew services stopped \(service)."
        } else {
          notice = "Unloaded \(label) from launchd."
        }
      } catch { messages[w.id] = error.localizedDescription }
    }
  }
  private func restart(_ w: Workload) {
    guard !acting.contains(w.id), w.section != .agents else { return }
    if let reason = w.restartReason {
      messages[w.id] = reason
      return
    }
    messages[w.id] = nil
    ownStops[w.id] = Date()
    acting.insert(w.id)
    Task {
      defer {
        acting.remove(w.id)
        refresh()
      }
      do {
        guard try await Launcher.restart(w) else {
          lingering.insert(w.id)
          messages[w.id] = "The original job is still running. No new copy was launched."
          return
        }
        notice = "Launch command opened in Terminal for \(name(w))."
      } catch {
        ownStops[w.id] = nil
        messages[w.id] = error.localizedDescription
        notice = error.localizedDescription
      }
    }
  }
  func launch(_ r: RecentServer) {
    Task {
      do {
        try await Launcher.relaunch(r)
        notice = "Launching \(r.name) in Terminal."
      } catch { notice = error.localizedDescription }
    }
  }
  func forget(_ r: RecentServer) {
    history.forget(r.id)
  }
  func togglePin(_ w: Workload) {
    guard !acting.contains(w.id) else { return }
    history.togglePin(w)
    if pinned(w) {
      marked.remove(w.id)
      armed = nil
    }
  }
  func beginRename(_ w: Workload) {
    select(w)
    renaming = w.id
    renameText = name(w)
    selected = w.id
  }
  func commitRename(_ w: Workload) {
    history.rename(w, to: renameText)
    renaming = nil
  }
  func agentHere(_ path: String, _ w: Workload) {
    Task {
      do { try await Launcher.agent(path, in: w.root.cwd) } catch {
        notice = error.localizedDescription
      }
    }
  }
  /// Return in the search field: open the selected or first server in the browser, else expand it.
  func activate() {
    if showsProcesses {
      inspectProcess()
      return
    }
    if page == .previews {
      openSelectedPreview()
      return
    }
    if page == .sessions, current == nil,
      let thread = selectedThread.flatMap(thread) ?? visibleConversations.first
    {
      showConversation(thread)
      return
    }
    guard let w = current ?? visibleRows.first else { return }
    if w.url != nil { openSite(w) } else { select(w) }
  }
  func copy(_ s: String, note: String = "Copied.") {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
    notice = note
  }

  // MARK: Keyboard

  /// Returns true when the key was consumed.
  func handle(_ event: NSEvent) -> Bool {
    // Arrow keys carry the function and numeric-pad flags; only the real modifiers matter here.
    let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
    if renaming != nil { return false }
    guard plan == nil, !welcoming else { return false }
    if event.keyCode == 37, flags == [.command] {
      page = .previews
      filter = nil
      search = ""
      resetSelection()
      focusRequest += 1
      return true
    }
    if inspecting != nil && event.window?.firstResponder is NSTextView { return false }
    if showsProcesses && inspecting == nil {
      if flags.isEmpty && [125, 126].contains(event.keyCode) {
        focusProcess(event.keyCode == 125 ? 1 : -1)
        return true
      }
      if event.keyCode == 34 && flags == [.command] {
        inspectProcess()
        return true
      }
      if flags.contains(.command) && [31, 35, 51].contains(event.keyCode) { return true }
    }
    if page == .sessions && inspecting == nil {
      if inspectingThread == nil && (event.keyCode == 125 || event.keyCode == 126) && flags.isEmpty
      {
        moveInSessions(event.keyCode == 125 ? 1 : -1)
        return true
      }
      if let thread = focusedThread.flatMap(thread) ?? conversation
        ?? selectedThread.flatMap(thread)
      {
        if event.keyCode == 31 && flags == [.command] {
          openChat(thread)
          return true
        }
        if event.keyCode == 34 && flags == [.command] {
          if conversation == nil { showConversation(thread) } else { back() }
          return true
        }
        if event.keyCode == 51 && flags.contains(.command) { return true }
      }
      if inspectingThread != nil {
        if flags.isEmpty && [125, 126].contains(event.keyCode) { return false }
        if flags.contains(.command) && [35, 51].contains(event.keyCode) { return true }
      }
    }
    if page == .previews && inspecting == nil {
      if event.keyCode == 125 && flags.isEmpty {
        movePreview(1)
        return true
      }
      if event.keyCode == 126 && flags.isEmpty {
        movePreview(-1)
        return true
      }
      if event.keyCode == 31 && flags == [.command] {
        openSelectedPreview(safari: true)
        return true
      }
    }
    if event.keyCode == 51, flags.contains(.command) {
      if event.isARepeat { return true }
      if inspecting == nil, let w = current {
        guard visibleRows.contains(where: { $0.id == w.id }), page != .review || canMark(w) else {
          return true
        }
      }
    }
    switch (event.keyCode, flags) {
    case (125, []) where inspecting == nil: move(1, in: visibleRows)
    case (126, []) where inspecting == nil: move(-1, in: visibleRows)
    case (34, [.command]):
      guard let w = current ?? visibleRows.first else { return false }
      if inspecting != nil { back() } else { select(w) }
    // ⌘1 to ⌘5 follow the tabs in the order you arranged them.
    case (18, [.command]): page = pageOrder[0]
    case (19, [.command]): page = pageOrder[1]
    case (20, [.command]): page = pageOrder[2]
    case (21, [.command]): page = pageOrder[3]
    case (23, [.command]): page = pageOrder[4]
    case (51, [.command]):
      guard let w = current, w.blocked == nil else { return false }
      arm(w, .terminate)
    case (51, [.command, .shift]):
      guard let w = current, w.blocked == nil else { return false }
      arm(w, .kill)
    case (31, [.command]):
      guard let w = current, w.url != nil else { return false }
      openSite(w)
    case (15, [.command]): refreshNow()
    case (35, [.command]):  // ⌘P pin
      guard let w = current else { return false }
      togglePin(w)
    default: return false
    }
    return true
  }
  private func move(_ delta: Int, in rows: [Workload]) {
    guard !rows.isEmpty else { return }
    var index: Int = delta > 0 ? 0 : rows.count - 1
    if let current = rows.firstIndex(where: { $0.id == selected }) { index = current + delta }
    index = max(0, min(rows.count - 1, index))
    armed = nil
    selected = rows[index].id
  }
}
