import BollardCore
import Foundation

/// Opt-in because the real, closed-panel inactivity threshold takes over a minute.
func autoCleanChecks() throws {
  let fm = FileManager.default
  let nonce = UUID().uuidString
  // Node's cwd and libproc use /private/var, while URL can shorten it to /var.
  guard let temp = realpath(fm.temporaryDirectory.path, nil) else {
    throw SafetyError("Cannot resolve the temporary directory.")
  }
  defer { free(temp) }
  let dir = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent(
    "bollard-auto-\(nonce)")
  try fm.createDirectory(
    at: dir, withIntermediateDirectories: false,
    attributes: [.posixPermissions: 0o700])
  func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
  func read(_ name: String) -> String? { try? String(contentsOf: file(name), encoding: .utf8) }
  try nonce.write(to: file("fixture"), atomically: true, encoding: .utf8)
  // Removing this private marker also lets the shims exit on an early test failure.
  defer { if read("fixture") == nonce { try? fm.removeItem(at: dir) } }
  let node = URL(fileURLWithPath: try nodeForChecks()).resolvingSymlinksInPath()
  let ownerScript = file("owner.cjs")
  let helperScript = file("bollard-mcp.cjs")
  try """
  const fs = require('node:fs')
  const { spawn } = require('node:child_process')
  const nonce = process.argv[2]
  const ticket = nonce + ' ' + process.pid
  setTimeout(() => process.exit(3), 25000)
  for (const role of ['quiet', 'reactivated']) {
    const child = spawn(process.execPath, [process.cwd() + '/bollard-mcp.cjs', '--mcp', role, nonce],
      { argv0: 'node', detached: true, stdio: 'ignore' })
    child.unref()
  }
  fs.writeFileSync('owner.ready', ticket, { flag: 'wx' })
  setInterval(() => {
    if (!fs.existsSync('fixture')) process.exit(2)
    if (fs.existsSync('detach') && fs.readFileSync('detach', 'utf8') === ticket) process.exit(0)
  }, 100)
  """.write(to: ownerScript, atomically: true, encoding: .utf8)
  try """
  const fs = require('node:fs')
  const [, , mode, role, nonce] = process.argv
  if (mode !== '--mcp' || fs.readFileSync('fixture', 'utf8') !== nonce) process.exit(1)
  const ticket = nonce + ' ' + process.pid
  fs.writeFileSync(role + '.ready', ticket, { flag: 'wx' })
  setTimeout(() => process.exit(3), 135000)
  let woke = false
  setInterval(() => {
    if (!fs.existsSync('fixture')) process.exit(2)
    if (fs.existsSync('finish') && fs.readFileSync('finish', 'utf8') === ticket) process.exit(0)
    if (role !== 'reactivated' || woke || !fs.existsSync('wake')) return
    if (fs.readFileSync('wake', 'utf8') !== ticket) return
    woke = true
    const base = process.cpuUsage()
    const deadline = Date.now() + 2000
    while (Date.now() < deadline) {
      const elapsed = process.cpuUsage(base)
      if (elapsed.user + elapsed.system >= 150000) break
    }
    fs.writeFileSync('awake', ticket, { flag: 'wx' })
  }, 500)
  """.write(to: helperScript, atomically: true, encoding: .utf8)

  let owner = Process()
  // exec preserves the Process PID and supplies the same argv[0] as a Node-hosted CLI agent.
  owner.executableURL = URL(fileURLWithPath: "/bin/bash")
  owner.arguments = [
    "-c", #"exec -a codex "$@""#, "bollard-fixture", node.path, ownerScript.path, nonce,
  ]
  owner.environment = ["PATH": "/usr/bin:/bin"]
  owner.currentDirectoryURL = dir
  owner.standardInput = FileHandle.nullDevice
  owner.standardOutput = FileHandle.nullDevice
  owner.standardError = FileHandle.nullDevice
  try owner.run()
  let ownerPID = owner.processIdentifier
  let roles = ["quiet", "reactivated"]
  func waitFor(_ description: String, _ predicate: () -> Bool) throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 8
    while !predicate() {
      guard ProcessInfo.processInfo.systemUptime < deadline else {
        throw SafetyError("Auto Clean fixture timed out waiting for \(description).")
      }
      Thread.sleep(forTimeInterval: 0.1)
    }
  }
  func ticket(_ pid: Int32) -> String { "\(nonce) \(pid)" }
  func verified(_ proc: Proc?, _ role: String, parent: Int32, expected: Identity? = nil) throws
    -> Proc
  {
    let args =
      role == "owner"
      ? ["codex", ownerScript.path, nonce]
      : ["node", helperScript.path, "--mcp", role, nonce]
    guard let p = proc, p.pid > 1, p.parent == parent, p.uid == getuid(), !p.zombie,
      p.identity.start > 0, p.identity.unique != 0, p.identity.version != 0,
      Native.generation(p.pid) == p.identity.version, expected == nil || p.identity == expected,
      p.path == node.path, p.cwd == dir.path, p.args == args,
      read("fixture") == nonce, read("\(role).ready") == ticket(p.pid)
    else {
      throw SafetyError(
        "Cannot verify \(role) fixture. Matched parent \(proc?.parent == parent), binary \(proc?.path == node.path), directory \(proc?.cwd == dir.path), command \(proc?.args == args) and marker \(proc.map { read("\(role).ready") == ticket($0.pid) } ?? false)."
      )
    }
    return p
  }
  try waitFor("owned processes") {
    (["owner"] + roles).allSatisfy { read("\($0).ready") != nil }
  }
  Thread.sleep(forTimeInterval: Policy.settleTime + 0.2)
  let initial = try Native.snapshot()
  let agent = try verified(initial[ownerPID], "owner", parent: getpid())
  let helpers = try roles.map { role -> Proc in
    let child = initial.values.first { $0.parent == ownerPID && $0.args.contains(role) }
    let p = try verified(child, role, parent: ownerPID)
    guard p.parentUnique == agent.identity.unique else {
      throw SafetyError("Stale fixture parent.")
    }
    return p
  }
  let scanner = BollardCore.Scanner()
  let attached = try scanner.scan(sampling: false)
  guard let row = attached.workloads.first(where: { $0.id == agent.identity }),
    row.section == .agents, row.kind.name == "Codex", !row.sharedHost, row.blocked == nil,
    Set(row.helpers.map(\.id)) == Set(helpers.map(\.identity)), row.members.count == 3,
    !row.autoCleanCandidate(at: Date())
  else { throw SafetyError("The simulated CLI agent must own both helpers before it exits.") }

  _ = try verified(
    try Native.snapshot()[ownerPID], "owner", parent: getpid(), expected: agent.identity)
  try ticket(ownerPID).write(to: file("detach"), atomically: true, encoding: .utf8)
  try waitFor("the CLI agent to exit") { !owner.isRunning }
  owner.waitUntilExit()
  guard owner.terminationReason == .exit, owner.terminationStatus == 0 else {
    throw SafetyError("Fixture owner did not exit voluntarily.")
  }

  func sample() throws -> [Workload] {
    let scan = try scanner.scan(sampling: false)
    return try helpers.map { helper in
      guard let w = scan.workloads.first(where: { $0.id == helper.identity }),
        w.section == .background, w.orphan, w.root.parent == 1, w.formerAgent == agent.identity,
        w.knownHelper, w.members.map(\.identity) == [helper.identity], w.excluded.isEmpty
      else { throw SafetyError("Lost observed ownership of fixture helper \(helper.pid).") }
      return w
    }
  }
  let start = ProcessInfo.processInfo.systemUptime
  var reviewed = try sample()
  guard reviewed.allSatisfy({ !$0.autoCleanCandidate(at: Date()) }) else {
    throw SafetyError("Freshly detached helpers must have a grace period.")
  }
  repeat {
    Thread.sleep(forTimeInterval: 10.25)
    reviewed = try sample()
    guard ProcessInfo.processInfo.systemUptime - start < 100 else {
      throw SafetyError("The closed-panel scans did not establish a minute of inactivity.")
    }
  } while ProcessInfo.processInfo.systemUptime - start <= 60
    || !reviewed.allSatisfy({ $0.autoCleanCandidate(at: Date()) })

  let quiet = reviewed[0]
  let active = reviewed[1]
  func verifySurvivors() throws -> [Int32: Proc] {
    let live = try Native.snapshot()
    guard live[ownerPID] == nil else { throw SafetyError("Fixture owner PID is present again.") }
    for (role, p) in zip(roles, helpers) {
      _ = try verified(live[p.pid], role, parent: 1, expected: p.identity)
      guard !live.values.contains(where: { $0.parent == p.pid }) else {
        throw SafetyError("Unexpected fixture child.")
      }
    }
    return live
  }
  _ = try verifySurvivors()
  try ticket(active.root.pid).write(to: file("wake"), atomically: true, encoding: .utf8)
  try waitFor("the sibling to reactivate") { read("awake") == ticket(active.root.pid) }
  let fresh = try verifySurvivors()
  guard let busy = fresh[active.root.pid], busy.cpuTime >= active.root.cpuTime + 100_000_000,
    !active.root.activity.stillQuiet(
      cpuThen: active.root.cpuTime, cpuNow: busy.cpuTime, now: Date())
  else { throw SafetyError("The sibling did not produce a measurable CPU burst.") }
  let results = Controller.stopAll([active, quiet], verifyInactivity: true)
  guard case .failure(let reason) = results[active.id], reason.message.contains("active"),
    let stopped = try results[quiet.id]?.get(), stopped.done,
    stopped.signalled.map(\.identity) == [quiet.id], results.count == 2
  else {
    throw SafetyError(
      "Expected one quiet helper stopped and the active sibling refused: \(results)")
  }

  let after = try scanner.scan(sampling: false)
  guard !after.workloads.contains(where: { $0.id == quiet.id }),
    let survivor = after.workloads.first(where: { $0.id == active.id }),
    !survivor.autoCleanCandidate(at: Date())
  else {
    throw SafetyError("Closed-panel rescan failed to preserve the reactivated sibling.")
  }
  _ = try verified(try Native.snapshot()[busy.pid], "reactivated", parent: 1, expected: active.id)
  try ticket(busy.pid).write(to: file("finish"), atomically: true, encoding: .utf8)
  guard try Controller.wait(for: [busy], upTo: 5).isEmpty else {
    throw SafetyError("The remaining fixture helper did not exit voluntarily.")
  }
  print(
    "Auto Clean passed after \(Int(ProcessInfo.processInfo.systemUptime - start))s of closed-panel observation. Verified agent exit, stopped only the quiet helper and preserved the reactivated sibling."
  )
}
