import BollardCore
import SwiftUI

struct ReviewSummary: View {
  let store: Store

  private struct Pool: Identifiable {
    let owner: Workload
    let count: Int
    let lowCPU: Int
    let memory: UInt64
    var id: Identity { owner.id }

    init?(_ owner: Workload) {
      let helpers = owner.helpers
      guard !helpers.isEmpty else { return nil }
      self.owner = owner
      count = helpers.count
      lowCPU = helpers.filter { $0.quiet && $0.warning == nil }.count
      memory = helpers.reduce(0) { $0 + $1.memory }
    }
  }

  var body: some View {
    let pools = store.all.compactMap(Pool.init).sorted { a, b in
      a.memory == b.memory ? a.id.pid < b.id.pid : a.memory > b.memory
    }
    let settled = store.threads.filter(\.settled)
    let linked = store.conversationWork
    let alerts = settled.filter { (linked[$0.id]?.alerts ?? 0) > 0 }
    let eligible = store.autoCleanReady
    let available = store.scan != nil && store.error == nil
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 10) {
        Image(
          systemName: !available ? "clock" : eligible.isEmpty ? "checkmark.circle.fill" : "sparkles"
        )
        .font(.system(size: 20)).foregroundStyle(
          !available ? Color.secondary : eligible.isEmpty ? .green : .orange)
        VStack(alignment: .leading, spacing: 3) {
          Text(
            !available
              ? "Waiting for a fresh scan"
              : eligible.isEmpty
                ? "No abandoned helpers to clean"
                : "\(eligible.count) helper\(eligible.count == 1 ? "" : "s") ready to clean"
          )
          .font(.system(size: 13, weight: .semibold))
          Text(
            !available || eligible.isEmpty
              ? "Only quiet helpers whose agent exited qualify."
              : "\(memoryText(eligible.reduce(0) { $0 + $1.memory })) footprint · review before stopping"
          )
          .foregroundStyle(.primary.opacity(0.7)).font(.system(size: 11))
        }
        Spacer(minLength: 0)
      }
      if !settled.isEmpty || !pools.isEmpty {
        Divider()
        if !settled.isEmpty {
          Button {
            inspectSettled()
          } label: {
            line(
              symbol: "checkmark.message",
              title: "\(settled.count) settled Codex thread\(settled.count == 1 ? "" : "s")",
              value: "Inspect")
          }.buttonStyle(.plain).help(
            "Threads whose latest turn completed, failed or was interrupted")
        }
        if !alerts.isEmpty {
          Menu {
            ForEach(alerts) { thread in
              Button(
                "\(thread.name) · \(thread.folder) · \(thread.id.uuidString.suffix(6).lowercased())"
              ) { inspectSettled(thread) }
            }
          } label: {
            line(
              symbol: "waveform.path.ecg", title: "Settled threads with activity",
              value: "\(alerts.count) thread\(alerts.count == 1 ? "" : "s")", menu: true)
          }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        }
        if !pools.isEmpty {
          let count = pools.reduce(0) { $0 + $1.count }
          let lowCPU = pools.reduce(0) { $0 + $1.lowCPU }
          let memory = pools.reduce(0) { $0 + $1.memory }
          Menu {
            ForEach(pools) { pool in
              Button(
                "\(store.name(pool.owner)) · \(pool.count) helpers · \(memoryText(pool.memory)) · PID \(String(pool.owner.root.pid))"
              ) {
                store.select(pool.owner)
              }
            }
          } label: {
            line(
              symbol: "lock", title: "\(count) attached helper\(count == 1 ? "" : "s")",
              value: lowCPU > 0 ? "\(lowCPU) low CPU" : memoryText(memory) + " footprint",
              menu: true)
          }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help(
              "Choose an owner to inspect. Low CPU means below 0.5% per process for at least three minutes."
            )
        }
      }
    }
    .font(.system(size: 12)).padding(12)
    .background(.fill.quaternary, in: .rect(cornerRadius: 14))
    .padding(.horizontal, 5).padding(.bottom, 6)
  }

  private func inspectSettled(_ thread: CodexSession? = nil) {
    store.page = .sessions
    store.threadFilter = .settled
    store.collapsed.remove("threads")
    if let thread { store.showConversation(thread) }
  }

  private func line(symbol: String, title: String, value: String, menu: Bool = false) -> some View {
    HStack(spacing: 7) {
      Image(systemName: symbol).frame(width: 19).foregroundStyle(.secondary)
      Text(title).lineLimit(1)
      Spacer(minLength: 4)
      Text(value).foregroundStyle(.primary.opacity(0.72)).monospacedDigit()
      Image(systemName: menu ? "chevron.down" : "chevron.right").font(
        .system(size: 10, weight: .semibold)
      ).foregroundStyle(.secondary)
    }.contentShape(.rect).frame(height: 19)
  }
}
