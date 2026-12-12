import AppKit
import BollardCore
import ImageIO
import SwiftUI

extension Store {
  var threadPressure: (row: Workload, counts: ThreadCounts)? {
    var found: (Workload, ThreadCounts)?
    for row in all {
      guard let counts = row.threads, counts.busy, counts.runnable > (found?.1.runnable ?? 0) else {
        continue
      }
      found = (row, counts)
    }
    return found
  }

  var previewDevices: [Workload] {
    all.filter { row in
      row.simulator != nil && (filter == nil || row.origin == filter)
        && row.matches(search, alias: name(row))
    }
  }

  func openSimulator(_ device: SimulatorDevice) {
    guard all.contains(where: { $0.simulator == device }) else {
      notice = "This simulator changed. Refreshing previews."
      refresh()
      return
    }
    SimulatorWindow.show(device)
    (NSApp.delegate as? AppDelegate)?.close(reason: "simulator")
  }
}

struct DeviceRow: View {
  let store: Store
  let row: Workload
  let device: SimulatorDevice
  var body: some View {
    HStack(spacing: 8) {
      Button {
        store.openSimulator(device)
      } label: {
        HStack(spacing: 9) {
          Tile(w: row)
          VStack(alignment: .leading, spacing: 3) {
            Text(device.name).font(.system(size: 13, weight: .semibold))
            Text(row.detail).font(.system(size: 11)).foregroundStyle(.secondary)
          }.lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          Image(systemName: "camera.viewfinder").foregroundStyle(.tint)
          Text("Preview").font(.system(size: 12, weight: .medium)).foregroundStyle(.tint)
        }.contentShape(.rect)
      }.buttonStyle(.plain)
        .help("Take a private snapshot of the currently booted simulator")
      Menu {
        Button("Preview Simulator") { store.openSimulator(device) }
        Button("Inspect Processes") { store.select(row) }
        Button("Copy Device ID") { store.copy(device.id.uuidString) }
      } label: {
        Image(systemName: "ellipsis.circle").font(.system(size: 15)).frame(width: 24, height: 25)
      }.menuButton("More actions for \(device.name)")
    }.padding(.horizontal, 9).frame(height: 50)
      .background(
        store.previewSelection == device.previewKey ? Color.accentColor.opacity(0.13) : Color.clear,
        in: .rect(cornerRadius: 12))
  }
}

extension SimulatorDevice {
  var previewKey: String { "device:" + id.uuidString }
}

/// One explicit frame request for a verified device. Some simctl releases treat "-" as a file.
enum SimulatorFrame {
  @concurrent static func read(_ device: SimulatorDevice) async throws -> CGImage {
    try Task.checkCancellation()
    guard device.stillBooted() else { throw SafetyError("This simulator is no longer running.") }
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(
      "Bollard-Frame-\(UUID())", isDirectory: true)
    try fm.createDirectory(
      at: folder, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: folder) }
    let url = folder.appendingPathComponent("frame.png")
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    task.currentDirectoryURL = folder
    task.arguments = ["simctl", "io", device.id.uuidString, "screenshot", "--type=png", url.path]
    task.standardInput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    try task.run()
    let timeout = Task.detached {
      try await Task.sleep(for: .seconds(12))
      if task.isRunning { task.terminate() }
    }
    defer {
      timeout.cancel()
      if task.isRunning { task.terminate() }
    }
    return try await withTaskCancellationHandler {
      task.waitUntilExit()
      try Task.checkCancellation()
      guard task.terminationStatus == 0, device.stillBooted(),
        let info = try? fm.attributesOfItem(atPath: url.path),
        info[.type] as? FileAttributeType == .typeRegular, let size = info[.size] as? Int,
        (1...32 * 1024 * 1024).contains(size)
      else {
        throw SafetyError(
          "The simulator didn’t provide a frame. Check that the device has finished starting.")
      }
      return try decode(Data(contentsOf: url))
    } onCancel: {
      if task.isRunning { task.terminate() }
    }
  }

  static func decode(_ data: Data) throws -> CGImage {
    guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetStatus(source) == .statusComplete,
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 3000,
        ] as CFDictionary)
    else { throw SafetyError("The simulator returned an unreadable image.") }
    return image
  }
}

@MainActor private final class SimulatorWindow: NSObject, NSWindowDelegate {
  private static var open: [UUID: SimulatorWindow] = [:]
  private let id: UUID
  private let window: NSWindow

  static func show(_ device: SimulatorDevice) {
    let current = open[device.id] ?? SimulatorWindow(device)
    open[device.id] = current
    current.window.contentView = NSHostingView(rootView: DeviceSnapshot(device: device))
    current.window.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }

  private init(_ device: SimulatorDevice) {
    id = device.id
    let size = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 900)
    window = NSWindow(
      contentRect: NSRect(
        x: 0, y: 0, width: min(540, size.width * 0.65), height: min(920, size.height * 0.83)),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    super.init()
    window.title = device.name + " — Bollard"
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.contentMinSize = CGSize(width: 340, height: 325)
    window.center()
  }

  func windowWillClose(_ notification: Notification) {
    window.contentView = nil
    Self.open[id] = nil
  }
}

private struct DeviceSnapshot: View {
  let device: SimulatorDevice
  @State private var image: CGImage?
  @State private var date: Date?
  @State private var error: String?
  @State private var revision = 0
  @State private var loading = true

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        if loading { ProgressView().controlSize(.small) }
        if let date { Text(date, style: .time).monospacedDigit().foregroundStyle(.secondary) }
        Spacer()
        if let app = NSRunningApplication.runningApplications(
          withBundleIdentifier: "com.apple.iphonesimulator"
        ).first {
          Button("Show Simulator") { app.activate() }
        }
        Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
          .disabled(loading).keyboardShortcut("r")
      }.controlSize(.small).padding(.horizontal, 14).padding(.vertical, 10)
      Divider()
      SwiftUI.Group {
        if let error {
          ContentUnavailableView(
            "Frame unavailable", systemImage: "iphone.slash", description: Text(error))
        } else if let image {
          Image(decorative: image, scale: 2).resizable().scaledToFit().accessibilityLabel(
            device.name + " simulator screen")
        } else {
          ProgressView("Capturing simulator…")
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(10)
    }.task(id: revision) {
      loading = true
      defer { if !Task.isCancelled { loading = false } }
      do {
        let next = try await SimulatorFrame.read(device)
        try Task.checkCancellation()
        error = nil
        image = next
        date = Date()
      } catch {
        if !Task.isCancelled {
          self.error = error.localizedDescription
          image = nil
          date = nil
        }
      }
    }
  }
}
