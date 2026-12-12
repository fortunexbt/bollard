import Foundation

struct PageCandidate: Sendable {
  let port: Int
  let https: Bool
  let inferred: Bool

  var url: URL? { URL(string: "\(https ? "https" : "http")://localhost:\(port)") }
}

/// Keep launcher flags with their server, including Wrangler's separate workerd processes.
private struct PageBranch {
  var bound: Set<Int> = []
  var requested: Set<Int> = []
  var control: Set<Int> = []
  var explicitOnly = false
  var https = false
  var recognized = false

  mutating func record(_ p: Proc, ports: [Int], web: Bool) {
    bound.formUnion(ports)
    recognized = recognized || web
    if p.base == "workerd" { explicitOnly = true }
    for (i, flag) in p.args.enumerated() {
      if flag == "--https" { https = true }
      if ["-p", "--port"].contains(flag), i + 1 < p.args.count, let port = Int(p.args[i + 1]) {
        requested.insert(port)
      }
      if flag.hasPrefix("--port=") || flag.hasPrefix("--socket-addr=entry="),
        let port = flag.split(whereSeparator: { $0 == "=" || $0 == ":" }).last.flatMap({ Int($0) })
      {
        requested.insert(port)
      }
      if [
        "--inspect", "--inspect-brk", "--inspector-addr", "--debug-port",
      ].contains(String(flag.prefix(while: { $0 != "=" }))) {
        let port: Int?
        if flag.contains("=") {
          port = flag.split(whereSeparator: { $0 == "=" || $0 == ":" }).last.flatMap { Int($0) }
        } else if flag == "--inspect" || flag == "--inspect-brk" {
          port = 9229
        } else {
          port = i + 1 < p.args.count ? Int(p.args[i + 1]) : nil
        }
        // A dynamically assigned inspector port cannot be excluded by number.
        if let port, port > 0 { control.insert(port) } else { explicitOnly = true }
      }
    }
  }

  var pages: [PageCandidate] {
    let possible = bound.subtracting(control)
    let explicit = requested.intersection(possible)
    let ports = explicitOnly || !explicit.isEmpty ? explicit : possible
    return ports.map { PageCandidate(port: $0, https: https, inferred: !recognized) }
  }
}

/// A browser destination backed by a known listener. Control sockets remain visible in Details.
extension Workload {
  private func discoverPages() -> [PageCandidate] {
    let local = listeners.filter {
      $0.transport == .tcp && (1...65535).contains($0.port)
        && ($0.wildcard || ["127.0.0.1", "::1", "localhost"].contains($0.address))
    }
    guard !local.isEmpty else { return [] }
    // A localhost URL cannot choose between unrelated IPv4 and IPv6 owners.
    let unambiguous = Dictionary(grouping: local, by: \.port).values.filter {
      Set($0.map(\.pid)).count == 1
    }.compactMap(\.first)
    let bound = Dictionary(grouping: unambiguous, by: \.pid).mapValues { $0.map(\.port) }
    guard !bound.isEmpty else { return [] }
    // A shell's quiet children do not split the path from launcher flags to a single server.
    let parents = Dictionary(
      members.map { ($0.pid, $0.parent) }, uniquingKeysWith: { first, _ in first })
    var relevant = Set<Int32>()
    for member in members where bound[member.pid] != nil || member.base == "workerd" {
      var pid = member.pid
      while let parent = parents[pid], relevant.insert(pid).inserted { pid = parent }
    }
    let active = members.filter { relevant.contains($0.pid) }
    let children = Dictionary(grouping: active, by: \.parent)
    // Only a one-process row can safely use the row's label as evidence for each socket.
    let single: Bool? = members.count == 1 && !kind.inferredWeb ? kind.web : nil
    var pending: [(Proc, Int32, Bool?)] = active.compactMap {
      parents[$0.parent] == nil ? ($0, $0.pid, single) : nil
    }
    var visited = Set<Int32>()
    var branches: [Int32: PageBranch] = [:]
    while let (process, branch, inherited) = pending.popLast() {
      guard visited.insert(process.pid).inserted else { continue }
      guard BrowserConnections.candidate(process),
        !process.args.contains(where: {
          $0 == "--remote-debugging-port" || $0.hasPrefix("--remote-debugging-port=")
        })
      else { continue }
      let known = Kinds.known(process.program, process)
      let web = known?.name == "Watcher" ? nil : known?.web ?? inherited
      if web != false {
        branches[branch, default: PageBranch()].record(
          process, ports: bound[process.pid] ?? [], web: web == true)
      }
      let next = children[process.pid] ?? []
      // A wrapper can run several independent programs. A recognized backend may also
      // launch a distinct server. Neither should lend its controls or scheme to a sibling.
      let split =
        known?.name != "Wrangler"
        && (next.count > 1
          || (bound[process.pid] != nil && next.first?.base != "workerd"))
      for child in next {
        pending.append((child, split ? child.pid : branch, split && web == true ? nil : web))
      }
    }
    return branches.values.flatMap(\.pages).sorted { $0.port < $1.port }
  }

  package static func preparePages(_ rows: inout [Workload], listeners: [Listener]) {
    var owners: [Int: Int32] = [:]
    var ambiguous = Set<Int>()
    for socket in listeners
    where socket.transport == .tcp
      && (socket.wildcard
        || ["127.0.0.1", "::1", "localhost"].contains(socket.address))
    {
      if let other = owners[socket.port], other != socket.pid { ambiguous.insert(socket.port) }
      owners[socket.port] = socket.pid
    }
    for index in rows.indices where rows[index].section == .servers {
      let candidates = rows[index].discoverPages()
      rows[index].cachedPages = candidates.filter { !ambiguous.contains($0.port) }
    }
  }

  fileprivate var pageCandidates: [PageCandidate] {
    guard section == .servers else { return [] }
    return cachedPages ?? discoverPages()
  }

  public var pagePorts: [Int] { pageCandidates.map(\.port) }

  public func inferredPage(port: Int) -> Bool {
    pageCandidates.first { $0.port == port }?.inferred ?? false
  }

  public func pageURL(port: Int) -> URL? {
    pageCandidates.first { $0.port == port }?.url
  }

  /// Explicit addresses must reach the same local listener as the discovery result.
  package func servesRoute(_ url: URL) -> Bool {
    guard let port = url.port, pageURL(port: port) != nil,
      let host = url.host()?.lowercased()
    else { return false }
    if host == "localhost" { return true }
    let ipv6 = host == "[::1]" || host == "::1"
    guard ipv6 || host.hasPrefix("127.") else { return false }
    return listeners.contains {
      guard $0.port == port, $0.transport == .tcp else { return false }
      if ipv6 { return $0.address == "::1" || ($0.wildcard && $0.address == "::") }
      return host == $0.address || ($0.wildcard && $0.address == "0.0.0.0")
    }
  }

  /// A URL valid at scan time may already belong to a different process when clicked.
  public func stillServing(_ url: URL) -> Bool {
    guard let port = url.port, pageURL(port: port) == url else { return false }
    return PreviewServer(self, port: port)?.serving() == true
  }
}

public struct LocalSite: Identifiable, Sendable {
  public var owner: Identity
  public var url: URL
  public var port: Int
  public var browsers: [String]
  public var inferredWeb = false
  public var id: String { "\(owner.unique)-\(owner.version)-\(port)" }
}

struct SiteCatalog {
  private var lastSeen: [String: (date: Date, browsers: [String])] = [:]

  mutating func update(rows: [Workload], browsers: [Int: [String]], at date: Date) -> [LocalSite] {
    var sites: [LocalSite] = []
    for row in rows where row.section == .servers {
      for page in row.pageCandidates {
        guard let url = page.url else { continue }
        let port = page.port
        var site = LocalSite(
          owner: row.id, url: url, port: port, browsers: [], inferredWeb: page.inferred)
        if let clients = browsers[port], !clients.isEmpty {
          lastSeen[site.id] = (date, clients)
        }
        if let seen = lastSeen[site.id], date.timeIntervalSince(seen.date) < 120 {
          site.browsers = seen.browsers
        }
        sites.append(site)
      }
    }
    let live = Set(sites.map(\.id))
    lastSeen = lastSeen.filter { live.contains($0.key) }
    return sites.sorted {
      if $0.browsers.isEmpty != $1.browsers.isEmpty { return !$0.browsers.isEmpty }
      return $0.owner.start > $1.owner.start
    }
  }
}
