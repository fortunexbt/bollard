import BollardCore
import SwiftUI

/// A short-lived lead the user can follow even if the spike subsided before they opened the menu.
struct ThreadSurge: Equatable {
  let owner: Identity
  let observed: Date
  let label: String

  static func latest(in scan: Scan, keeping previous: Self?) -> Self? {
    var busiest: (Identity, ThreadCounts)?
    var retained: Self?
    for row in scan.workloads {
      if let previous, row.id == previous.owner,
        (0...90).contains(scan.date.timeIntervalSince(previous.observed))
      {
        retained = previous
      }
      guard let counts = row.threads, counts.busy else { continue }
      if let active = busiest?.1.runnable, active >= counts.runnable { continue }
      busiest = (row.id, counts)
    }
    guard let (owner, counts) = busiest else { return retained }
    return Self(owner: owner, observed: scan.date, label: counts.activeLabel)
  }

  func summary(at date: Date) -> String {
    if date == observed { return label + " threads" }
    return label + " · " + uptimeText(max(1, date.timeIntervalSince(observed))) + " ago"
  }
}

extension Store {
  var queriedPort: Int? {
    guard !showsProcesses, page != .review, !search.isEmpty,
      case .port(let port) = SearchTarget(
        search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()[...]),
      (1...Ports.dynamicEnd).contains(port)
    else { return nil }
    return port
  }
}

struct DiscoveryHints: View {
  let store: Store

  var body: some View {
    if let port = store.queriedPort {
      PortHint(store: store, port: port).id(port)
    } else if store.page == .activity, store.metric == nil || store.metric == .cpu,
      store.search.isEmpty, store.filter == nil, store.error == nil,
      let alert = store.threadSurge,
      let job = store.workload(alert.owner), let date = store.scan?.date
    {
      Button {
        store.select(job)
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "waveform.path.ecg").foregroundStyle(.orange)
          Text(store.name(job)).fontWeight(.semibold).truncationMode(.middle)
          Spacer(minLength: 0)
          Text(alert.summary(at: date)).monospacedDigit().foregroundStyle(.secondary)
            .layoutPriority(1)
          Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.tertiary)
        }
        .lineLimit(1).font(.system(size: 12))
        .padding(.horizontal, 10).frame(height: 32)
        .background(.orange.opacity(0.10), in: .rect(cornerRadius: 10))
        .contentShape(.rect)
      }.buttonStyle(.plain)
        .help(
          "Inspect the group with the most threads running or waiting for CPU time in a recent sample."
        )
        .padding(.horizontal, 14).padding(.bottom, 4)
    }
  }
}

private struct PortHint: View {
  let store: Store
  let port: Int
  @State private var result: Ports.Suggestion?

  var body: some View {
    HStack(spacing: 7) {
      Image(
        systemName: result == nil
          ? "circle.dotted" : result?.free == true ? "checkmark.circle.fill" : "circle.fill"
      )
      .foregroundStyle(result == nil ? Color.secondary : result?.free == true ? .green : .orange)
      .imageScale(result?.free == false ? .small : .medium)
      Text("TCP \(String(port))").fontWeight(.medium)
      Text(state).foregroundStyle(.secondary)
      Spacer(minLength: 0)
      if let choice = result?.available {
        Button(
          result?.free == true ? "Copy Port" : "Copy Free Port \(String(choice))",
          systemImage: "doc.on.doc"
        ) {
          Task {
            let free = await Task.detached { Ports.isFree(choice) }.value
            guard store.visible, store.queriedPort == port else { return }
            if free {
              store.copy(String(choice), note: "Copied TCP port \(choice).")
            } else {
              store.notice = "Port \(choice) changed. Checking again."
              store.refreshNow()
            }
          }
        }.buttonStyle(.borderless)
          .help("This checks local TCP bindings. Copying a port does not reserve it.")
      }
    }.lineLimit(1).font(.system(size: 12)).controlSize(.small)
      .padding(.horizontal, 19).frame(height: 30)
      .task(id: store.visible && store.inspecting == nil ? store.scan?.date : nil) {
        guard store.visible, store.inspecting == nil else { return }
        if result == nil {
          do { try await Task.sleep(for: .milliseconds(210)) } catch { return }
        }
        let status = await Task.detached { Ports.suggestion(for: port) }.value
        if !Task.isCancelled { result = status }
      }
  }

  private var state: String {
    guard let result else { return "Checking…" }
    if result.free { return "Available" }
    let known = store.scan?.listeners.contains { $0.transport == .tcp && $0.port == port } == true
    return known ? "In use" : "Unavailable"
  }
}
