import Foundation
import ProcessBridge

/// A Simulator boots a parallel process tree, often from a versioned runtime mount.
extension Policy {
  static func simulatorGroups(
    in all: [Int32: Proc], children: [Int32: [Proc]], sockets: [Int32: [Listener]]
  ) -> [Workload] {
    let me = getuid()
    var groups: [Workload] = []
    var seen = Set<Int32>()
    for root in all.values
    where root.base == "launchd_sim" && root.uid == me
      && root.traits.contains(.simulator) && !root.zombie
    {
      var pending = [root]
      var members: [Proc] = []
      while let p = pending.popLast() {
        guard seen.insert(p.pid).inserted else { continue }
        members.append(p)
        for child in children[p.pid] ?? []
        where child.uid == me && !child.zombie
          && child.base != "launchd_sim"
          && (child.parentUnique == 0 || child.parentUnique == p.identity.unique)
        {
          pending.append(child)
        }
      }
      members.sort { $0.pid < $1.pid }
      let runtime =
        root.path.split(separator: "/").first { $0.hasSuffix(".simruntime") }
        .map { String($0.dropLast(".simruntime".count)) } ?? "Apple"
      let name = runtime + " Simulator"
      let symbol =
        runtime.hasPrefix("watchOS")
        ? "applewatch" : runtime.hasPrefix("tvOS") ? "appletv" : "iphone"
      groups.append(
        Workload(
          root: root, members: members, excluded: [],
          kind: Kind(name: "Simulator", icon: symbol), name: name,
          detail: "\(runtime) · \(members.count) processes",
          listeners: members.flatMap { sockets[$0.pid] ?? [] },
          provenance: "Simulator · \(runtime)", origin: "Simulator", orphan: false,
          section: .system,
          cautions: [],
          blocked: "Manage this device in Simulator. Its apps and services stay running.",
          launchdLabel: nil))
    }
    return groups
  }
}

extension Workload {
  public var isSimulator: Bool {
    section == .system && root.base == "launchd_sim" && root.traits.contains(.simulator)
  }

  /// Missing readings remain unknown. A partial count is a lower bound, never a zero estimate.
  public var threads: ThreadCounts? {
    var counts = ThreadCounts()
    for member in members {
      guard let total = member.threadCount, let running = member.runnableThreads else { continue }
      counts.total += total
      counts.runnable += running
      counts.measured += 1
    }
    guard counts.measured > 0 else { return nil }
    counts.complete = counts.measured == members.count
    return counts
  }
}

public struct ThreadCounts: Sendable, Equatable {
  public fileprivate(set) var total = 0
  public fileprivate(set) var runnable = 0
  public fileprivate(set) var measured = 0
  public fileprivate(set) var complete = false
  public static var busyThreshold: Int { max(16, ProcessInfo.processInfo.activeProcessorCount * 2) }
  public var busy: Bool { runnable >= Self.busyThreshold }
  public var activeLabel: String { "\(runnable)\(complete ? "" : "+") runnable" }
}

public struct SimulatorDevice: Sendable, Hashable, Identifiable {
  public let id: UUID
  public let name: String
  private let launcher: Identity

  private struct Record: Decodable {
    let udid: UUID
    let name: String
    let state: Int

    enum CodingKeys: String, CodingKey {
      case udid = "UDID"
      case name, state
    }
  }

  /// Never ask CoreSimulator to start or enumerate a device. Match a booted device's own record
  /// to an unambiguous UUID seen on the launcher or at least two of its runtime processes.
  package static func read(
    _ row: Workload, home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> Self? {
    guard row.isSimulator else { return nil }
    let ids = row.members.compactMap { p -> UUID? in
      guard p.traits.contains(.simulator),
        p.identity == row.id || (p.parent == row.root.pid && p.parentUnique == row.id.unique)
      else { return nil }
      return p.simulatorID
    }
    guard let id = ids.first, ids.allSatisfy({ $0 == id }),
      ids.count > 1 || row.root.simulatorID == id,
      let record = device(id, home: home)
    else { return nil }
    return Self(id: id, name: record.name, launcher: row.id)
  }

  private static func device(_ id: UUID, home: URL) -> Record? {
    let file = home.appendingPathComponent(
      "Library/Developer/CoreSimulator/Devices/\(id.uuidString)/device.plist")
    guard let data = MetadataFile.read(file, maxBytes: 65536),
      let record = try? PropertyListDecoder().decode(Record.self, from: data),
      record.udid == id, record.state == 3, (1...160).contains(record.name.count),
      record.name.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return record
  }

  public func stillBooted() -> Bool {
    var identity = DPIdentity()
    return launcher.unique != 0 && launcher.version != 0
      && dp_identity(launcher.pid, &identity) == 1
      && identity.unique == launcher.unique && identity.version == launcher.version
      && Self.device(id, home: FileManager.default.homeDirectoryForCurrentUser) != nil
  }
}
