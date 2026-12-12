import BollardCore
import Foundation
import ProcessBridge

func browserChecks() {
  let test = PolicyTests()
  let network = ["--type=utility", "--utility-sub-type=network.mojom.NetworkService"]
  var all: [Int32: Proc] = [
    10: test.p(10, 1, "/Applications/Safari.app/Contents/MacOS/Safari", ["Safari"]),
    11: test.p(11, 1, "/System/com.apple.WebKit.Networking", []),
    12: test.p(12, 13, "/tmp/com.apple.WebKit.Networking.Development", []),
    13: test.p(13, 1, "/tmp/Playwright.app/Contents/MacOS/Playwright", ["Playwright"]),
    14: test.p(14, 1, "/tmp/com.apple.WebKit.Networking", []),
    15: test.p(15, 1, "/tmp/Google Chrome", ["Google Chrome", "--headless=new"]),
    16: test.p(16, 15, "/tmp/Google Chrome Helper", ["Google Chrome Helper"] + network),
    17: test.p(17, 15, "/tmp/Google Chrome Helper", ["Google Chrome Helper", "--type=renderer"]),
    18: test.p(18, 1, "/tmp/chrome-headless-shell", ["chrome-headless-shell"] + network),
    19: test.p(19, 1, "/tmp/safaridriver", ["safaridriver"]),
    20: test.p(20, 1, test.node, ["node", "server.js"]),
    21: test.p(21, 1, test.node, ["node", "/tmp/node_modules/playwright/cli.js", "run-driver"]),
    22: test.p(22, 1, test.node, ["node", "/tmp/node_modules/chrome-devtools-mcp/cli.js"]),
    23: test.p(23, 1, "/tmp/Safari", ["Safari"]),
    24: test.p(24, 1, "/tmp/Safari", ["Safari"]),
  ]
  all[11]?.responsible = 10
  all[23]?.uid = getuid() &+ 1
  all[24]?.status = 5
  let listeners = [
    test.l(3000, 20), Listener(port: 4000, address: "::1", pid: 20),
    test.l(5000, 20, wildcard: true),
    test.l(5353, 20, .udp), Listener(port: 6000, address: "192.168.1.1", pid: 20),
    test.l(9222, 15), test.l(9515, 19), test.l(9323, 21), test.l(8081, 22), test.l(9999, 99),
  ]
  var scanned = Set<Int32>()
  let labels = BrowserConnections.match(processes: all, listeners: listeners) { process, ports in
    test.check(Set(ports) == [3000, 4000, 5000], "only local TCP page candidates cross the bridge")
    scanned.insert(process.pid)
    switch process.pid {
    case 10, 11, 16, 18: return [3000, 3000, 9222, 1234]
    case 12: return [4000]
    case 14: return [5000]
    default: return []
    }
  }
  test.check(
    scanned == [10, 11, 12, 13, 14, 15, 16, 18],
    "only this user's live browsers and networking helpers are inspected")
  test.check(
    labels == [
      3000: ["Chrome Headless", "Safari"], 4000: ["Playwright WebKit"], 5000: ["WebKit"],
    ],
    "a shared listener gets distinct browser labels, with WebKit attribution only when known")
  _ = BrowserConnections.match(processes: all, listeners: [test.l(9222, 15)]) { _, _ in
    fatalError("no descriptor reads when the only listener belongs to a browser")
  }
  let app = "/Applications/Google Chrome.app/Contents"
  let browser = test.p(31, 1, "\(app)/MacOS/Google Chrome", ["Google Chrome", "--headless=new"])
  let name = "Google Chrome Helper (Aperitif)"
  let path = "\(app)/Frameworks/\(name).app/Contents/MacOS/\(name)"
  var helper = test.p(32, 31, path, [name] + network)
  helper.parentUnique = browser.identity.unique
  func verifyHelper(_ owner: Proc, _ client: Proc, _ expected: String? = nil, line: Int = #line) {
    var inspected = false
    let matches = BrowserConnections.match(
      processes: [20: all[20]!, 31: owner, 32: client],
      listeners: [test.l(3000, 20), test.l(9222, 32)]
    ) { process, ports in
      test.check(ports == [3000], "browser helper ports never become page candidates", line: line)
      guard process.pid == 32 else { return [] }
      inspected = true
      return [3000]
    }
    test.check(
      inspected == (expected != nil) && matches[3000] == expected.map { [$0] },
      "only the verified browser network service may label a page", line: line)
  }
  verifyHelper(browser, helper, "Chrome Headless")
  verifyHelper(test.p(31, 1, browser.path, ["Google Chrome"]), helper, "Chrome")
  verifyHelper(browser, test.p(32, 31, path, [name]))
  verifyHelper(browser, test.p(32, 31, path, [name, "--type=utility"]))
  verifyHelper(browser, test.p(32, 31, path, [name, "--type=renderer", network[1]]))
  verifyHelper(browser, test.p(32, 31, path, [name, "--type=gpu-process"] + network))
  verifyHelper(browser, test.p(32, 31, "/tmp/Other.app/Contents/MacOS/\(name)", [name] + network))
  verifyHelper(browser, test.p(32, 31, "\(app)/MacOS/Chromium Helper (Aperitif)", network))
  verifyHelper(test.p(31, 1, "/tmp/Google Chrome", []), test.p(32, 31, "/tmp/\(name)", network))
  var foreign = browser
  foreign.uid = getuid() &+ 1
  verifyHelper(foreign, helper)
  var exited = browser
  exited.status = 5
  verifyHelper(exited, helper)
  helper.parentUnique &+= 1
  verifyHelper(browser, helper)
  print("Browser checks passed: browser names, WebKit ownership and controller exclusions")
}

/// Both sockets belong to this test. No browser, external host or development server is contacted.
func browserSocketChecks() throws {
  func verify<T>(_ address: inout T, _ family: Int32, _ port: (T) -> UInt16) throws {
    let server = socket(family, SOCK_STREAM, 0)
    guard server >= 0 else { throw SafetyError("Cannot create loopback fixture.") }
    defer { close(server) }
    let client = socket(family, SOCK_STREAM, 0)
    guard client >= 0 else { throw SafetyError("Cannot create fixture client.") }
    defer { close(client) }
    var length = socklen_t(MemoryLayout<T>.size)
    let ready = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(server, $0, length) == 0 && listen(server, 1) == 0
          && getsockname(server, $0, &length) == 0 && connect(client, $0, length) == 0
      }
    }
    guard ready else { throw SafetyError("Cannot connect the two fixture sockets.") }
    let expected = UInt16(bigEndian: port(address))
    var flags = [UInt8](repeating: 0, count: 2)
    guard dp_browser_ports(getpid(), [0, expected], &flags, 2) == 1, flags == [0, 1] else {
      throw SafetyError("The live loopback connection was missing for family \(family).")
    }
  }
  var v4 = sockaddr_in()
  v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
  v4.sin_family = sa_family_t(AF_INET)
  v4.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
  try verify(&v4, AF_INET) { $0.sin_port }
  var v6 = sockaddr_in6()
  v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
  v6.sin6_family = sa_family_t(AF_INET6)
  v6.sin6_addr = in6addr_loopback
  try verify(&v6, AF_INET6) { $0.sin6_port }
  try verifyReboundServer()
  print(
    "Browser socket checks passed: IPv4, IPv6 and a live server switching ports on the same descriptor"
  )
}

private func verifyReboundServer() throws {
  func bound() throws -> (fd: Int32, port: Int) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw SafetyError("Cannot create the rebind fixture.") }
    var address = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    address.sin_len = UInt8(length)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
    let ready = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
      }
    }
    guard ready else {
      close(fd)
      throw SafetyError("Cannot bind the rebind fixture.")
    }
    return (fd, Int(UInt16(bigEndian: address.sin_port)))
  }
  let first = try bound()
  defer { close(first.fd) }
  let second = try bound()
  defer { close(second.fd) }
  let scanner = Scanner()
  func listening() throws -> Set<Int> {
    Set(
      try scanner.scan().listeners.compactMap {
        $0.pid == getpid() && $0.transport == .tcp && [first.port, second.port].contains($0.port)
          ? $0.port : nil
      })
  }
  guard listen(first.fd, 1) == 0, try listening() == [first.port],
    listen(second.fd, 1) == 0, dup2(second.fd, first.fd) == first.fd,
    try listening() == [second.port]
  else { throw SafetyError("The first scan after rebinding did not reflect the new listener.") }
}
