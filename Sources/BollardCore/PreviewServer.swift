import CryptoKit
import Foundation
import ProcessBridge

/// Retain the identity of the selected listener, never a workload's arguments or history.
public struct PreviewServer: Equatable, Sendable {
  private struct Holder: Hashable, Sendable {
    let identity: Identity
    let listener: Listener
  }
  private let root: Identity
  private let holders: Set<Holder>

  public init?(_ workload: Workload, port: Int) {
    let matches = workload.listeners.filter {
      $0.port == port && $0.transport == .tcp
        && ($0.wildcard || ["127.0.0.1", "::1", "localhost"].contains($0.address))
    }
    guard !matches.isEmpty else { return nil }
    var holders = Set<Holder>()
    for socket in matches {
      guard socket.socket != 0,
        let process = workload.members.first(where: { $0.pid == socket.pid })
      else { return nil }
      holders.insert(Holder(identity: process.identity, listener: socket))
    }
    self.root = workload.id
    self.holders = holders
  }

  /// CLI and MCP handoffs have no scan. Read only this user's listening descriptors and
  /// confirm that the selected socket still belongs to the same process generation.
  static func capture(_ url: URL) -> Self? {
    guard !url.isFileURL, let listeners = try? Native.sockets() else { return nil }
    let endpoint = matching(url, listeners: listeners) { pid in
      var raw = DPIdentity()
      guard let entries = try? Native.table(),
        let entry = entries.first(where: { $0.pid == pid && $0.uid == getuid() && $0.status != 5 }),
        dp_identity(pid, &raw) == 1
      else { return nil }
      return Identity(pid: pid, start: entry.start, unique: raw.unique, version: raw.version)
    }
    guard let endpoint, endpoint.serving() else { return nil }
    return endpoint
  }

  private init(owner: Identity, sockets: [Listener]) {
    root = owner
    holders = Set(sockets.map { Holder(identity: owner, listener: $0) })
  }

  package static func matching(
    _ url: URL, listeners: [Listener], identity: (Int32) -> Identity?
  ) -> Self? {
    guard let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https"
    else { return nil }
    let port = url.port ?? (scheme == "https" ? 443 : 80)
    let matches = listeners.filter { socket in
      guard socket.transport == .tcp, socket.port == port else { return false }
      if host == "localhost" {
        return socket.wildcard || ["127.0.0.1", "::1", "localhost"].contains(socket.address)
      }
      if host == "::1" || host == "[::1]" {
        return socket.address == "::1" || (socket.wildcard && socket.address == "::")
      }
      return host.hasPrefix("127.")
        && (host == socket.address || (socket.wildcard && socket.address == "0.0.0.0"))
    }
    guard let pid = matches.first?.pid, pid > 0,
      matches.allSatisfy({ $0.pid == pid && $0.socket != 0 }),
      let owner = identity(pid), owner.pid == pid, owner.start != 0, owner.unique != 0,
      owner.version != 0
    else { return nil }
    return Self(owner: owner, sockets: matches)
  }

  /// Keep kernel identifiers out of the shelf. Descriptor ordering can change between scans.
  var fingerprint: Data {
    let keys = holders.map { holder in
      let owner = holder.identity
      let socket = holder.listener
      return
        "\(owner.pid)|\(owner.start)|\(owner.unique)|\(owner.version)|\(socket.address)|\(socket.port)|\(socket.socket)"
    }
    return Data(SHA256.hash(data: Data(keys.sorted().joined(separator: "\n").utf8)))
  }

  public func serving() -> Bool {
    func matches(_ id: Identity) -> Bool {
      var raw = DPIdentity()
      return id.unique != 0 && id.version != 0 && dp_identity(id.pid, &raw) == 1
        && raw.unique == id.unique && raw.version == id.version
    }
    return matches(root)
      && holders.allSatisfy {
        Native.sockets(of: $0.identity.pid).contains($0.listener) && matches($0.identity)
      }
  }
}
