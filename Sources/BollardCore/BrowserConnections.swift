import Foundation
import ProcessBridge

/// A live loopback connection is evidence of a browser using a server, not a list of open tabs.
public enum BrowserConnections {
  private static let chromium = [
    "google chrome": "Chrome", "google chrome for testing": "Chrome",
    "google chrome canary": "Chrome", "chrome": "Chrome", "chromium": "Chromium",
    "brave browser": "Brave", "microsoft edge": "Edge", "dia": "Dia", "arc": "Arc",
    "chrome-headless-shell": "Chrome Headless", "chrome_headless_shell": "Chrome Headless",
    "headless_shell": "Chrome Headless", "headless chrome": "Chrome Headless",
  ]
  private static let controllers: Set<String> = [
    "safaridriver", "chromedriver", "geckodriver", "msedgedriver", "playwright", "playwright-core",
    "mcpbridge", "node_repl",
  ]

  private static let aperitif = " helper (aperitif)"
  private static let networkService = "--utility-sub-type=network.mojom.NetworkService"

  private static func chromiumName(_ p: Proc) -> String? {
    if p.base.hasSuffix(aperitif) { return chromium[String(p.base.dropLast(aperitif.count))] }
    return chromium[p.base.hasSuffix(" helper") ? String(p.base.dropLast(7)) : p.base]
  }
  private static func webKitName(_ p: Proc) -> String? {
    switch p.base {
    case "safari", "safari technology preview": return "Safari"
    case "playwright" where p.outerBundle != nil: return "Playwright WebKit"
    case "minibrowser": return "WebKit"
    default: return nil
    }
  }
  private static func browser(_ p: Proc, in all: [Int32: Proc]) -> String? {
    if let name = webKitName(p) { return name }
    if p.base == "com.apple.webkit.networking"
      || p.base == "com.apple.webkit.networking.development"
    {
      for id in [p.responsible, p.parent] {
        if let owner = all[id], owner.uid == p.uid, let name = webKitName(owner) { return name }
      }
      return "WebKit"
    }
    guard let name = chromiumName(p) else { return nil }
    if p.args.contains(where: { $0.hasPrefix("--type=") }),
      !p.args.contains(networkService)
    {
      return nil
    }
    func headless(_ process: Proc) -> Bool {
      process.args.contains {
        $0 == "--headless" || $0 == "--headless=new" || $0 == "--headless=old"
      }
    }
    // Agent-launched Chrome can use a decorated helper name. Only its network utility
    // inherits the identity of the live browser that launched it.
    if p.base.hasSuffix(aperitif) {
      guard let bundle = p.outerBundle, let owner = all[p.parent], !owner.zombie,
        owner.uid == p.uid, owner.outerBundle == bundle, p.base == owner.base + aperitif,
        p.parentUnique == 0 || owner.identity.unique == p.parentUnique,
        p.args.contains(networkService),
        p.args.filter({ $0.hasPrefix("--type=") }) == ["--type=utility"]
      else { return nil }
      return !name.hasSuffix(" Headless") && (headless(owner) || headless(p))
        ? "\(name) Headless" : name
    }
    if name.hasSuffix(" Headless") { return name }
    if headless(p) { return "\(name) Headless" }
    for id in [p.parent, p.responsible] {
      if let owner = all[id], owner.uid == p.uid, let family = chromiumName(owner) {
        if family.hasSuffix(" Headless") { return family }
        if headless(owner) { return "\(family) Headless" }
      }
    }
    return name
  }

  static func candidate(_ owner: Proc) -> Bool {
    guard !owner.zombie, owner.uid == getuid(), chromiumName(owner) == nil,
      webKitName(owner) == nil, !owner.base.hasPrefix("com.apple.webkit."),
      Policy.agent(owner) == nil, !controllers.contains(owner.base)
    else { return false }
    let names = owner.program.names
    return owner.program.mcpName == nil && !names.contains(where: controllers.contains)
      && !owner.args.contains("--mcp") && !owner.args.contains("mcp")
  }

  public static func read(processes: [Int32: Proc], listeners: [Listener]) -> [Int: [String]] {
    match(processes: processes, listeners: listeners) { process, ports in
      var flags = [UInt8](repeating: 0, count: ports.count)
      guard dp_browser_ports(process.pid, ports, &flags, Int32(ports.count)) > 0 else { return [] }
      var identity = DPIdentity()
      guard dp_identity(process.pid, &identity) == 1, identity.unique == process.identity.unique,
        identity.version == process.identity.version
      else { return [] }
      return ports.indices.compactMap { flags[$0] == 1 ? ports[$0] : nil }
    }
  }

  package static func match(
    processes: [Int32: Proc], listeners: [Listener], active: (Proc, [UInt16]) -> [UInt16]
  ) -> [Int: [String]] {
    var candidates = Set<UInt16>()
    var excluded = Set<UInt16>()
    for l in listeners where l.transport == .tcp && l.port > 0 {
      guard l.wildcard || l.address == "::1" || l.address.hasPrefix("127."),
        let port = UInt16(exactly: l.port)
      else { continue }
      guard let owner = processes[l.pid], candidate(owner) else {
        excluded.insert(port)
        continue
      }
      candidates.insert(port)
    }
    candidates.subtract(excluded)
    guard !candidates.isEmpty else { return [:] }
    let ports = Array(candidates)
    var labels: [Int: Set<String>] = [:]
    let uid = getuid()
    for process in processes.values where process.uid == uid && !process.zombie {
      guard let label = browser(process, in: processes) else { continue }
      for port in active(process, ports) where candidates.contains(port) {
        labels[Int(port), default: []].insert(label)
      }
    }
    return labels.mapValues { $0.sorted() }
  }
}
