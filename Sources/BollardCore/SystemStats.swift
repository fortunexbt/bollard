import Darwin
import Foundation
import ProcessBridge

public enum MemoryPressure: Int32, Equatable, Sendable {
  case normal = 1
  case warning = 2
  case critical = 4
  public var label: String {
    switch self {
    case .normal: "Normal"
    case .warning: "Elevated"
    case .critical: "Critical"
    }
  }
}

/// What the whole Mac is doing, as the menu bar shows it.
public struct SystemSample: Sendable, Equatable {
  public var hasRates: Bool
  /// Share of all cores that were busy since the previous sample, 0 to 100.
  public var cpu: Double
  public var oneMinuteLoad: Double?
  /// App memory, wired memory and the compressor: what Activity Monitor calls Memory Used.
  public var memoryUsed: UInt64
  public var memoryTotal: UInt64
  public var compressed: UInt64
  public var pressure: MemoryPressure?
  public var swap: UInt64?
  /// Bytes a second through the physical network interfaces since the previous sample.
  public var received: Double
  public var sent: Double
}

/// One owner samples the kernel counters on a timer without launching subprocesses.
public final class SystemSampler {
  private var ticks: (busy: UInt64, total: UInt64) = (0, 0)
  private var bytes: [UInt32: DPTraffic]
  private var time = ProcessInfo.processInfo.systemUptime
  private let total = ProcessInfo.processInfo.physicalMemory
  private let host = mach_host_self()
  public init() {
    ticks = Self.cpuTicks(host)
    bytes = Self.networkBytes()
  }
  deinit { mach_port_deallocate(mach_task_self_, host) }

  public func sample() -> SystemSample {
    let now = ProcessInfo.processInfo.systemUptime
    let elapsed = max(now - time, 0.001)
    let nextTicks = Self.cpuTicks(host)
    let nextBytes = Self.networkBytes()
    defer {
      ticks = nextTicks
      bytes = nextBytes
      time = now
    }
    let span = nextTicks.total > ticks.total ? Double(nextTicks.total - ticks.total) : 0
    let valid = span > 0 && ticks.total > 0 && nextTicks.busy >= ticks.busy && elapsed >= 0.12
    // Hot-plugging a second interface must not count its entire lifetime as one sample.
    var received = 0.0
    var sent = 0.0
    for (index, current) in nextBytes {
      guard let old = bytes[index], elapsed >= 0.12 else { continue }
      received += Double(Self.increment(old.received, current.received)) / elapsed
      sent += Double(Self.increment(old.sent, current.sent)) / elapsed
    }
    let memory = Self.memoryUsed(host)
    var usage = xsw_usage()
    var size = MemoryLayout.size(ofValue: usage)
    let available = sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0
    var pressureCode: Int32 = 0
    size = MemoryLayout.size(ofValue: pressureCode)
    let hasPressure =
      sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureCode, &size, nil, 0) == 0
    var load = 0.0
    let hasLoad = getloadavg(&load, 1) == 1
    return SystemSample(
      hasRates: valid,
      cpu: valid ? min(100, Double(nextTicks.busy - ticks.busy) / span * 100) : 0,
      oneMinuteLoad: hasLoad ? load : nil,
      memoryUsed: memory.used, memoryTotal: total, compressed: memory.compressed,
      pressure: hasPressure ? MemoryPressure(rawValue: pressureCode) : nil,
      swap: available ? usage.xsu_used : nil,
      received: received, sent: sent)
  }

  static func cpuTicks(_ host: mach_port_t) -> (busy: UInt64, total: UInt64) {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(
      MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return (0, 0) }
    let (user, system, idle, nice) = info.cpu_ticks
    let busy = UInt64(user) + UInt64(system) + UInt64(nice)
    return (busy, busy + UInt64(idle))
  }
  static func memoryUsed(_ host: mach_port_t) -> (used: UInt64, compressed: UInt64) {
    var info = vm_statistics64()
    var count = mach_msg_type_number_t(
      MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        host_statistics64(host, HOST_VM_INFO64, $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return (0, 0) }
    let app =
      UInt64(info.internal_page_count)
      - min(
        UInt64(info.internal_page_count), UInt64(info.purgeable_count))
    let pages = app + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
    return (
      pages * UInt64(getpagesize()), UInt64(info.compressor_page_count) * UInt64(getpagesize())
    )
  }
  package static func increment(_ old: UInt64, _ new: UInt64) -> UInt64 {
    if new >= old { return new - old }
    // Near the 4 GiB boundary this is a wrap. Larger backward steps indicate a reset.
    let modulus = UInt64(UInt32.max) + 1
    guard old < modulus, old >= modulus * 7 / 8, new < modulus / 8 else { return 0 }
    return new + modulus - old
  }
  /// Samples of the Ethernet and Wi-Fi interfaces. Loopback is left out, since a dev server
  /// talking to itself is not network use, and so are tunnels, whose traffic is already counted
  /// on the interface that carries it.
  private static func networkBytes() -> [UInt32: DPTraffic] {
    var counters = [DPTraffic](repeating: DPTraffic(), count: 64)
    let count = dp_network_samples(&counters, Int32(counters.count))
    var samples = [UInt32: DPTraffic]()
    for value in counters.prefix(Int(count)) { samples[value.index] = value }
    if !samples.isEmpty { return samples }
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [:] }
    defer { freeifaddrs(list) }
    var next = list
    while let entry = next {
      defer { next = entry.pointee.ifa_next }
      guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
        String(cString: entry.pointee.ifa_name).hasPrefix("en"),
        let data = entry.pointee.ifa_data?.assumingMemoryBound(to: if_data.self)
      else { continue }
      let index = if_nametoindex(entry.pointee.ifa_name)
      samples[index] = DPTraffic(
        index: index, received: UInt64(data.pointee.ifi_ibytes),
        sent: UInt64(data.pointee.ifi_obytes))
    }
    return samples
  }
}

/// `840K`, `1.2M`, `15M`, `1.1G`: a byte count or rate in at most four characters.
public func compactBytes(_ value: Double) -> String {
  let units = ["K", "M", "G", "T"]
  var scaled = max(value, 0) / 1000
  var unit = 0
  while scaled >= 999.5, unit < units.count - 1 {
    scaled /= 1000
    unit += 1
  }
  return
    (scaled < 9.95 && unit > 0 ? String(format: "%.1f", scaled) : String(format: "%.0f", scaled))
    + units[unit]
}
