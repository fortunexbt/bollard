import AppKit
import BollardCore
import SwiftUI

/// The process view is a separate, read-only snapshot. An observation can never be a stop target.
extension Store {
  var showsProcesses: Bool {
    byProcess && (metric == .cpu || metric == .memory)
  }

  var matchingProcesses: [ProcessReading] {
    guard !search.isEmpty else { return readings }
    let terms = search.lowercased().split(whereSeparator: \.isWhitespace)
    return readings.filter { p in
      let termsForProcess = p.name.lowercased() + (p.system ? " macos" : " user")
      return terms.allSatisfy { term in
        if case .process(let pid) = SearchTarget(term) { return p.id.pid == pid }
        if let n = Int32(term) { return p.id.pid == n }
        return termsForProcess.contains(term)
      }
    }
  }

  func focusProcess(_ delta: Int) {
    let rows = matchingProcesses
    guard !rows.isEmpty else { return }
    let index = rows.firstIndex { $0.id == processFocus } ?? (delta > 0 ? -1 : rows.count)
    processDetails = nil
    processFocus = rows[min(rows.count - 1, max(0, index + delta))].id
  }

  func inspectProcess(_ reading: ProcessReading? = nil) {
    guard let id = reading?.id ?? processFocus ?? matchingProcesses.first?.id else { return }
    processFocus = id
    processDetails = processDetails == id ? nil : id
  }

  func owner(of reading: ProcessReading) -> Workload? {
    guard !reading.system, reading.id.start > 0 else { return nil }
    return all.first { w in
      w.members.contains { $0.pid == reading.id.pid && $0.identity.start == reading.id.start }
    }
  }

  nonisolated static func ranked(_ rows: [ProcessReading], memory: Bool) -> [ProcessReading] {
    rows.sorted {
      if memory, $0.resident != $1.resident { return $0.resident > $1.resident }
      if !memory, $0.cpu != $1.cpu { return $0.cpu > $1.cpu }
      return $0.id.pid < $1.id.pid
    }
  }

  func loadProcessReadings() async {
    guard visible, showsProcesses, inspecting == nil, !moving else { return }
    let memory = metric == .memory
    do {
      let snapshot = try await Task.detached(priority: .userInitiated) {
        try Self.ranked(ProcessReading.snapshot(), memory: memory)
      }.value
      guard !Task.isCancelled, showsProcesses, visible, inspecting == nil, !moving else { return }
      readingsError = nil
      if let focus = processFocus, !snapshot.contains(where: { $0.id == focus }) {
        processDetails = nil
        processFocus = nil
      }
      readings = snapshot
    } catch {
      // On a loaded Mac ps can miss its deadline for a refresh or two. The last readings are a
      // better answer than an error in their place.
      if !Task.isCancelled, readings.isEmpty { readingsError = error.localizedDescription }
    }
  }
}

struct MetricScope: View {
  @Bindable var store: Store

  var body: some View {
    HStack(spacing: 10) {
      Picker("View by", selection: $store.byProcess) {
        Text("Workloads").tag(false)
        Text("Processes").tag(true)
      }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 206, alignment: .leading)
      Spacer(minLength: 0)
      if store.showsProcesses {
        Text(store.metric == .memory ? "Resident memory" : "CPU per core")
          .font(.system(size: 11)).foregroundStyle(.secondary)
      }
      Button {
        store.metric = nil
      } label: {
        Image(systemName: "xmark.circle.fill")
      }
      .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close readings").help(
        "Close readings · Esc")
    }.controlSize(.small).padding(.horizontal, 18).padding(.vertical, 5)
  }
}

struct ProcessList: View {
  let store: Store
  /// Room under the footer for the page bar, which floats over the page.
  var bottomInset: Double = 0
  /// Keeps the list to one column, as when the inspector sits beside it.
  var single = false

  var body: some View {
    let items = store.matchingProcesses
    let open = store.processDetails
    // A Mac can run hundreds of processes, and readings refresh every few seconds: the list
    // makes only the rows near the view. Wide, the rows run down each column in turn under a
    // copy of the header.
    var lines = [
      TableLine(
        id: "processes", height: nil, flow: .echo,
        content: .view {
          AnyView(
            HStack(spacing: 8) {
              Label(
                store.readings.isEmpty ? "Processes" : "\(items.count) processes",
                systemImage: "lock")
              Spacer()
              Text("CPU").frame(width: 60, alignment: .trailing)
              Text("Resident").frame(width: 64, alignment: .trailing)
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
              .padding(.horizontal, 10).padding(.vertical, 5))
        })
    ]
    func note(_ id: String, @ViewBuilder _ content: @escaping () -> some View) {
      lines.append(
        TableLine(
          id: id, height: nil,
          content: .view { AnyView(VStack { content() }.frame(maxWidth: .infinity)) }))
    }
    if let message = store.readingsError {
      note("error") {
        Text(message).font(.system(size: 12)).foregroundStyle(.secondary).padding()
        Button("Try Again") { store.refreshNow() }
      }
    } else if store.readings.isEmpty {
      note("measuring") {
        ProgressView("Measuring processes…").controlSize(.small).padding(.top, 40)
      }
    } else if items.isEmpty {
      note("none") { ContentUnavailableView.search(text: store.search) }
    } else {
      for reading in items {
        lines.append(
          TableLine(
            id: "process:\(reading.id)", height: nil, flow: .ranked,
            sizing: reading.id == open ? "process-open" : "process",
            content: .view { AnyView(ReadingRow(store: store, reading: reading)) }))
      }
    }
    return VStack(spacing: 0) {
      // The footer, not the list, sits on the page bar.
      WorkTable(
        store: store, lines: lines, bottomInset: 0, scrollRequest: store.scrollRequest,
        focus: (open ?? store.processFocus).map { "process:\($0)" }, single: single)
      Text("Read only  ·  Your processes and macOS services")
        .font(.system(size: 11)).foregroundStyle(.secondary).padding(.vertical, 8)
        .padding(.bottom, bottomInset)
        .help(
          "CPU is a recent per-core estimate. Resident memory may count shared pages more than once."
        )
    }
    .task(id: store.visible && store.inspecting == nil ? store.refreshReadings : nil) {
      guard store.visible, store.inspecting == nil else { return }
      while !Task.isCancelled {
        await store.loadProcessReadings()
        try? await Task.sleep(for: .seconds(4), tolerance: .milliseconds(300))
      }
    }
    .onDisappear { store.scrolling = false }
  }
}

private struct ReadingRow: View {
  let store: Store
  let reading: ProcessReading
  @State private var hovering = false

  var body: some View {
    let selected = store.processFocus == reading.id
    let open = store.processDetails == reading.id
    VStack(alignment: .leading, spacing: 5) {
      Button {
        store.inspectProcess(reading)
      } label: {
        HStack(spacing: 8) {
          Image(systemName: reading.system ? "gearshape" : "terminal")
            .font(.system(size: 13, weight: .medium)).foregroundStyle(
              reading.system ? Color.secondary : .accentColor
            )
            .frame(width: 21)
          VStack(alignment: .leading, spacing: 1) {
            Text(reading.name).font(.system(size: 12, weight: .medium)).truncationMode(.middle)
              .lineLimit(1)
            Text((reading.system ? "macOS" : "User") + " · PID " + String(reading.id.pid))
              .font(.system(size: 10)).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
          Text(String(format: "%.1f%%", reading.cpu)).frame(width: 60, alignment: .trailing)
            .fontWeight(store.metric == .cpu ? .semibold : .regular)
          Text(memoryText(reading.resident)).frame(width: 64, alignment: .trailing)
            .fontWeight(store.metric == .memory ? .semibold : .regular)
        }.font(.system(size: 11)).monospacedDigit().contentShape(.rect)
      }.buttonStyle(.plain).accessibilityHint("Show process information")
      if open {
        HStack {
          if let owner = store.owner(of: reading) {
            Button("Inspect " + store.name(owner)) { store.select(owner) }
              .buttonStyle(.link).lineLimit(1).truncationMode(.middle)
          } else {
            Text("No linked workload").foregroundStyle(.secondary)
          }
          Spacer()
          Button("Copy PID") { store.copy(String(reading.id.pid)) }.controlSize(.small)
        }.font(.system(size: 11)).padding(.leading, 29)
      }
    }
    .padding(.horizontal, 10).padding(.vertical, 5)
    .background(
      selected ? Color.accentColor.opacity(0.15) : hovering ? Color.primary.opacity(0.065) : .clear,
      in: .rect(cornerRadius: 9)
    )
    .onHover { hovering = $0 && !store.scrolling }
  }
}
