import Foundation
import ProcessBridge
import Synchronization

public enum Native {
  static func cString<T>(_ value: inout T) -> String {
    withUnsafePointer(to: &value) {
      $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { String(cString: $0) }
    }
  }
  public static func table() throws -> [DPEntry] {
    var buffer = [DPEntry](repeating: DPEntry(), count: 8192)
    let count = dp_table(&buffer, Int32(buffer.count))
    guard count > 0 else { throw SafetyError("Process table unavailable: \(errorText(count))") }
    return Array(buffer.prefix(Int(count)))
  }
  private static let argumentCapacity = 262144
  /// A full record for one of this user's processes, or the kernel's bare entry for anyone else's.
  static func proc(_ e: DPEntry, me: uid_t) -> Proc? {
    var comm = e.comm
    let name = cString(&comm)
    var raw = DPIdentity()
    guard e.uid == me, e.status != 5 else {
      var p = Proc(
        pid: e.pid, parent: e.ppid, start: e.start, unique: 0, version: 0, pgid: e.pgid,
        uid: e.uid, path: "", cwd: "", args: [])
      p.status = e.status
      p.comm = name
      return p
    }
    guard dp_identity(e.pid, &raw) == 1 else { return nil }
    var tags = DPThreadTags()
    let argv = [CChar](unsafeUninitializedCapacity: argumentCapacity) { buffer, count in
      count = max(0, Int(dp_args(e.pid, buffer.baseAddress!, Int32(buffer.count), &tags)))
    }
    let args = argv.withUnsafeBytes { bytes -> [String] in
      // Each argument, including an empty one, has its own NUL terminator.
      guard !bytes.isEmpty else { return [] }
      return bytes.dropLast().split(separator: 0, omittingEmptySubsequences: false)
        .map { String(decoding: $0, as: UTF8.self) }
    }
    var p = Proc(
      pid: e.pid, parent: e.ppid, start: e.start, unique: raw.unique, version: raw.version,
      parentUnique: raw.parent_unique, pgid: e.pgid, uid: e.uid, path: cString(&raw.path),
      cwd: cwd(e.pid), args: args)
    p.status = e.status
    p.foreground = e.foreground != 0
    p.hasTerminal = e.tty != 0
    if tags.codex.0 != 0 { p.codexThread = UUID(uuidString: cString(&tags.codex)) }
    if tags.t3.0 != 0 { p.t3Thread = cString(&tags.t3) }
    p.t3Terminal = tags.t3_terminal != 0
    if tags.simulator.0 != 0 && p.traits.contains(.simulator) {
      p.simulatorID = UUID(uuidString: cString(&tags.simulator))
    }
    p.responsible = dp_responsible(e.pid)
    if p.comm.isEmpty { p.comm = name }
    return p
  }
  /// One result per index, in order, worked out on every core once there are enough to share.
  /// A first scan reads each process the user owns, and in turn that was most of a one-shot
  /// `bollard --json`.
  package static func each<T>(_ count: Int, _ read: @Sendable (Int) -> T) -> [T] {
    guard count >= 64 else { return (0..<count).map(read) }
    return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
      // Each index is written once, by the one thread that was handed it.
      nonisolated(unsafe) let slots = buffer.baseAddress!
      DispatchQueue.concurrentPerform(iterations: count) { (slots + $0).initialize(to: read($0)) }
      initialized = count
    }
  }
  /// The process generation, which exec advances. 0 when the process is gone.
  package static func generation(_ pid: Int32) -> Int32 { dp_generation(pid) }
  static func cwd(_ pid: Int32) -> String {
    var buffer = [CChar](repeating: 0, count: 4096)
    guard dp_cwd(pid, &buffer, Int32(buffer.count)) == 1 else { return "" }
    return buffer.withUnsafeBytes { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  }
  package static func usage(_ pid: Int32) -> (memory: UInt64, resident: UInt64, cpu: UInt64)? {
    var raw = DPUsage()
    guard dp_usage(pid, &raw) == 1 else { return nil }
    return (raw.footprint == 0 ? raw.resident : raw.footprint, raw.resident, raw.cpu)
  }
  /// A complete uncached snapshot for control paths, which must not trust a cached scan.
  public static func snapshot() throws -> [Int32: Proc] {
    let me = getuid()
    var all: [Int32: Proc] = [:]
    let entries = try table()
    all.reserveCapacity(entries.count)
    for e in entries where e.pid > 0 {
      guard var p = proc(e, me: me) else { continue }
      if let u = usage(e.pid) {
        p.memory = u.memory
        p.resident = u.resident
        p.cpuTime = u.cpu
      }
      all[e.pid] = p
    }
    return all
  }
  /// Every socket this user's processes can be reached on, one record per holding process.
  public static func sockets() throws -> [Listener] {
    let me = getuid()
    return try table().filter { $0.uid == me && $0.pid > 0 }.flatMap { sockets(of: $0.pid) }
  }
  static func hasNoListeners(_ pid: Int32) -> Bool { dp_no_listeners(pid) == 1 }
  static func sockets(of pid: Int32) -> [Listener] {
    var raw: UnsafeMutablePointer<DPSocket>?
    let count = dp_sockets(pid, &raw)
    defer { free(raw) }
    guard count > 0 else { return [] }
    return UnsafeBufferPointer(start: raw, count: Int(count)).map { s in
      var s = s
      let transport: Transport =
        s.transport == DP_UDP ? .udp : s.transport == DP_UNIX ? .unix : .tcp
      return Listener(
        port: Int(s.port), address: transport == .unix ? "" : addressText(&s.address, s.family),
        wildcard: s.wildcard != 0, pid: s.pid, transport: transport,
        path: transport == .unix ? cString(&s.path) : "", socket: s.socket)
    }
  }
  static func addressText<T>(_ address: inout T, _ family: UInt8) -> String {
    withUnsafeBytes(of: &address) { bytes in
      // An IPv4 listener on a dual-stack socket reads better as the IPv4 address it is.
      let mapped =
        family == 6 && bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff
        && bytes[11] == 0xff
      var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
      if family == 4 || mapped {
        inet_ntop(AF_INET, bytes.baseAddress! + (mapped ? 12 : 0), &text, socklen_t(text.count))
      } else {
        inet_ntop(AF_INET6, bytes.baseAddress!, &text, socklen_t(text.count))
      }
      return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
  }
  public static func signal(_ p: Proc, _ sig: Int32) throws {
    let code = dp_signal(p.pid, p.identity.start, p.identity.unique, p.identity.version, sig)
    guard code == 0 else {
      throw SafetyError(
        code == ESRCH
          ? "Process \(p.pid) already exited or changed identity."
          : "Signal refused for \(p.pid): \(errorText(-code))")
    }
  }
  static func errorText(_ code: Int32) -> String { String(cString: strerror(abs(code))) }
  /// Commands still running past their deadline.
  private static let stuck = Mutex<Set<String>>([])
  /// Written once by the reading thread before it signals.
  private final class Output: @unchecked Sendable {
    var data = Data()
    let done = DispatchSemaphore(value: 0)
  }
  public static func output(_ path: String, _ args: [String], timeout: TimeInterval = 3) throws
    -> String
  {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = pipe
    let name = URL(fileURLWithPath: path).lastPathComponent
    let command = ([path] + args).joined(separator: "\u{0}")
    guard stuck.withLock({ $0.insert(command).inserted }) else {
      throw SafetyError("\(name) has not finished since an earlier call.")
    }
    do { try process.run() } catch {
      stuck.withLock { _ = $0.remove(command) }
      throw error
    }
    // A child blocked in the kernel can't be killed until that call returns, which on a loaded Mac
    // took minutes. So it's read on another thread and left there at the deadline, and the same
    // command isn't started again until it has gone.
    let read = Output()
    DispatchQueue.global().async {
      read.data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      stuck.withLock { _ = $0.remove(command) }
      read.done.signal()
    }
    guard read.done.wait(timeout: .now() + timeout) == .success else {
      process.terminate()
      throw SafetyError("\(name) did not finish within \(Int(timeout.rounded(.up))) seconds.")
    }
    let text = String(decoding: read.data, as: UTF8.self)
    guard process.terminationStatus == 0 else {
      let line =
        text.split(separator: "\n").last.map(String.init) ?? "exit \(process.terminationStatus)"
      throw SafetyError("\(name): \(line)")
    }
    return text
  }
  /// launchd answers in this process in a few milliseconds. Waiting for `launchctl list` to start
  /// and print was a third of a first scan on a busy Mac, so it is only the fallback.
  public static func launchdLabels() throws -> [Int32: String] {
    var result: [Int32: String] = [:]
    var jobs: UnsafeMutablePointer<DPJob>?
    let count = dp_launchd_jobs(&jobs)
    defer { free(jobs) }
    if count >= 0 {
      for var job in UnsafeBufferPointer(start: jobs, count: Int(count)) {
        result[job.pid] = cString(&job.label)
      }
      return result
    }
    for line in try output("/bin/launchctl", ["list"]).split(separator: "\n") {
      let c = line.split(whereSeparator: { $0.isWhitespace })
      if c.count >= 3, let pid = Int32(c[0]) { result[pid] = String(c[2]) }
    }
    return result
  }
}

public struct Scan: Sendable {
  public var workloads: [Workload]
  public var listeners: [Listener]
  public var count: Int
  public var duration: Double
  public var date: Date
  public var sites: [LocalSite] = []
  package mutating func clearConversationDetails() {
    for i in workloads.indices {
      workloads[i].conversations.removeAll()
      workloads[i].session = nil
      workloads[i].t3 = nil
    }
  }
  package init(
    workloads: [Workload], listeners: [Listener], count: Int, duration: Double, date: Date,
    sites: [LocalSite] = []
  ) {
    self.workloads = workloads
    self.listeners = listeners
    self.count = count
    self.duration = duration
    self.date = date
    self.sites = sites
  }
}

/// Builds a process snapshot cheaply: a short read per process for the table, one descriptor walk
/// for sockets, and the fuller per-process reads only for generations not seen before.
public final class Scanner {
  /// One record per PID. Reuse it only while generation, parent and credentials still match.
  private var previous: [Int32: Proc] = [:]
  private var orphans = Set<Identity>()
  private var ownership = AgentOwnership()
  private var threadTitles = ThreadTitles()
  private var t3Sessions = T3Sessions()
  private var sites = SiteCatalog()
  private var activities: [Identity: (date: Date, cpu: UInt64, activity: Activity)] = [:]
  private var launcherCache = LaunchOwnershipCache()
  private var history: [Identity: [Sample]] = [:]
  private var generationBucket = 0
  public init() {}

  /// Closed scans measure agents, tagged jobs and surviving helpers, retaining evidence across openings.
  /// `apps` are the PIDs of the applications the user has open, which only AppKit knows.
  public func scan(
    sampling: Bool = true, apps: Set<Int32> = [], titles: Bool = false,
    browserActivity: Bool = false
  ) throws -> Scan {
    try scan(
      sampling: sampling, apps: apps, titles: titles, browserActivity: browserActivity, retry: true)
  }

  private func scan(
    sampling: Bool, apps: Set<Int32>, titles: Bool, browserActivity: Bool, retry: Bool
  ) throws -> Scan {
    let begin = Date()
    let entries = try Native.table()
    let me = getuid()
    var all: [Int32: Proc] = [:]
    all.reserveCapacity(entries.count)
    func keep(_ record: Proc, _ e: DPEntry, _ name: String) {
      var p = record
      p.tableName = name
      p.parent = e.ppid
      p.pgid = e.pgid
      p.status = e.status
      p.foreground = e.foreground != 0
      p.hasTerminal = e.tty != 0
      p.cpu = 0
      p.threadCount = nil
      p.runnableThreads = nil
      p.activity = Activity()
      all[e.pid] = p
    }
    var unread: [(entry: DPEntry, name: String)] = []
    for e in entries where e.pid > 0 {
      var comm = e.comm
      let name = Native.cString(&comm)
      // exec keeps the PID and start time but replaces the program, so a changed name means the
      // cached record describes something that no longer exists.
      let cached = previous[e.pid].flatMap {
        $0.identity.start == e.start && $0.tableName == name
          && $0.parent == e.ppid && $0.uid == e.uid && $0.zombie == (e.status == 5) ? $0 : nil
      }
      if let cached { keep(cached, e, name) } else { unread.append((e, name)) }
    }
    let pending = unread
    // Only a first scan reads enough to repay waking every core. On a busy Mac a later scan still
    // finds dozens of new processes, and reading those in parallel cost the idle app CPU.
    let read =
      previous.isEmpty
      ? Native.each(pending.count) { Native.proc(pending[$0].entry, me: me) }
      : pending.map { Native.proc($0.entry, me: me) }
    for (record, (e, name)) in zip(read, pending) {
      if let record { keep(record, e, name) }
    }
    guard !all.isEmpty else { throw SafetyError("Process access unavailable.") }
    // A server can close, rebind or start listening without changing descriptor numbers or types.
    // Read the sockets directly so the preview list follows those changes on the very next scan.
    var sockets: [Listener] = []
    for p in all.values where p.uid == me && !p.zombie {
      sockets += Native.sockets(of: p.pid)
    }
    let listeners = Policy.owners(sockets, in: all)
    for (id, p) in all where p.uid == me && p.parent == 1 {
      if let old = previous[id], old.identity == p.identity, old.parent != 1,
        let parent = previous[old.parent], all[old.parent]?.identity != parent.identity
      {
        orphans.insert(p.identity)
      }
    }
    orphans = orphans.filter { all[$0.pid]?.identity == $0 }
    let labels = launcherCache.current(in: all)
    var workloads = Policy.workloads(
      all, listeners: listeners, labels: labels, orphans: orphans, apps: apps)
    // Roots a label has hidden, such as Apple's own agents, stay in the lookup set; dropping them
    // would forget the label and show them again on the next scan.
    let roots = workloads.map(\.root) + labels.keys.compactMap { all[$0] }
    if let fresh = try? launcherCache.update(
      roots: roots, processes: all, lookup: Native.launchdLabels), fresh != labels
    {
      workloads = Policy.workloads(
        all, listeners: listeners, labels: fresh, orphans: orphans, apps: apps)
    }
    // An exec into a program of the same name is only visible in the process generation. Check it
    // for what is on display, where a stale record would mislabel a row or refuse a Stop.
    var stale = Set<Int32>()
    // Recheck young runtimes every scan. Stagger older processes to catch a late same-name exec.
    let young = UInt64(max(0, begin.timeIntervalSince1970 - 30) * 1e6)
    let buckets = sampling ? 8 : 2
    generationBucket = (generationBucket + 1) % buckets
    for p in workloads.lazy.flatMap(\.members)
    where p.identity.start > young || Int(p.pid) % buckets == generationBucket {
      // A process that has exited reads as generation 0. That is churn, not a stale record.
      let now = Native.generation(p.pid)
      guard now != 0, now != p.identity.version else { continue }
      stale.insert(p.pid)
    }
    if !stale.isEmpty, retry {
      // Keep what this pass read, so the next one rereads only the stale records. A first scan has
      // no earlier one to reuse, and it read every process twice whenever an exec was in flight,
      // which on a busy Mac was one scan in three.
      previous = all
      for pid in stale { previous[pid] = nil }
      return try scan(
        sampling: sampling, apps: apps, titles: titles, browserActivity: browserActivity,
        retry: false)
    }
    ownership.update(&workloads, live: all, now: begin)
    if !titles {
      threadTitles = ThreadTitles()
      t3Sessions = T3Sessions()
    }
    if sampling && titles {
      t3Sessions.update(&workloads, at: begin)
      let ids = Set(workloads.flatMap { $0.members.compactMap(\.codexThread) })
      let names = threadTitles.update(ids: ids, at: begin)
      if !names.isEmpty {
        for i in workloads.indices {
          for id in Set(workloads[i].members.compactMap(\.codexThread)) {
            workloads[i].conversations[id] = names[id]
          }
        }
      }
    }
    // Keep measuring agents while the menu is closed. An idle host may have one busy helper.
    activities = activities.filter { all[$0.key.pid]?.identity == $0.key }
    // Resource sampling only for processes that are displayed.
    var sampled = Set<Int32>()
    sampled.reserveCapacity(activities.count)
    for index in workloads.indices {
      let agent = workloads[index].section == .agents
      let simulator = workloads[index].isSimulator
      if simulator, let device = SimulatorDevice.read(workloads[index]) {
        workloads[index].simulator = device
        workloads[index].name = device.name
      }
      if sampling && agent && titles {
        workloads[index].session = AgentSession.read(workloads[index].root, at: begin)
      }
      let watch =
        agent || simulator || workloads[index].formerAgent != nil
        || (!sampling
          && workloads[index].members.contains { $0.codexThread != nil || $0.t3Thread != nil })
      guard sampling || watch else { continue }
      for m in workloads[index].members.indices {
        var p = workloads[index].members[m]
        if !sampled.insert(p.pid).inserted, let s = all[p.pid] {
          p = s
        } else {
          if let u = Native.usage(p.pid) {
            p.memory = u.memory
            p.resident = u.resident
            p.cpuTime = u.cpu
            let old = activities[p.identity]
            let interval = old.map { begin.timeIntervalSince($0.date) } ?? 0
            let measured = old.map { interval > 0 && interval <= 90 && u.cpu >= $0.cpu } ?? false
            // Always a figure, so a one-shot scan and a panel opened after a long rest don't call
            // a busy process idle. Only consecutive samples count as evidence of activity below.
            p.cpu = CPUSample(cpu: u.cpu, date: begin).percent(
              since: old.map { CPUSample(cpu: $0.cpu, date: $0.date) }, start: p.identity.start)
            var running: Int32 = -1
            let threads = dp_thread_count(p.pid, &running)
            p.threadCount = threads < 0 ? nil : Int(threads)
            p.runnableThreads = running >= 0 && running <= threads ? Int(running) : nil
            p.activity = old?.activity ?? Activity()
            p.activity.record(
              cpu: measured ? p.cpu : nil, threads: p.threadCount, memory: u.memory, at: begin)
            activities[p.identity] = (begin, u.cpu, p.activity)
          } else {
            activities[p.identity] = nil
            p.activity = Activity()
            p.threadCount = nil
            p.runnableThreads = nil
          }
          all[p.pid] = p
        }
        workloads[index].members[m] = p
        if p.pid == workloads[index].root.pid { workloads[index].root = p }
        if p.pid == workloads[index].lead.pid { workloads[index].lead = p }
      }
      let w = workloads[index]
      var samples = history[w.id] ?? []
      samples.append(Sample(cpu: w.cpu, memory: w.memory))
      if samples.count > 60 { samples.removeFirst(samples.count - 60) }
      history[w.id] = samples
      workloads[index].history = samples
      guard sampling else { continue }
      // Directories can change after launch; reread the ones on display for the next scan.
      for p in (w.root.pid == w.lead.pid ? [w.root] : [w.root, w.lead]) {
        let cwd = Native.cwd(p.pid)
        if !cwd.isEmpty { all[p.pid]?.cwd = cwd }
      }
    }
    let shown = Set(workloads.map(\.id))
    history = history.filter { shown.contains($0.key) }
    previous = all
    for pid in stale { previous[pid] = nil }
    Workload.preparePages(&workloads, listeners: listeners)
    let ports = browserActivity ? Set(workloads.flatMap(\.pagePorts)) : []
    let clients =
      browserActivity && !ports.isEmpty
      ? BrowserConnections.read(
        processes: all, listeners: listeners.filter { ports.contains($0.port) }) : [:]
    let previews = sites.update(rows: workloads, browsers: clients, at: begin)
    return Scan(
      workloads: workloads, listeners: listeners, count: all.count,
      duration: Date().timeIntervalSince(begin), date: Date(), sites: previews)
  }
}

/// Owns scan state on its own executor. Control actions always take fresh snapshots.
public actor ProcessMonitor {
  private let scanner = Scanner()
  public init() {}
  public func scan(sampling: Bool, apps: Set<Int32>, titles: Bool, browserActivity: Bool) throws
    -> Scan
  {
    try scanner.scan(
      sampling: sampling, apps: apps, titles: titles, browserActivity: browserActivity)
  }
}
