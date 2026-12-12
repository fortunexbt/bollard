import BollardCore
import SwiftUI

/// A host may multiplex many conversations. Group only by a proven thread ID, then by tool.
struct SessionDetail: View {
  let store: Store
  let w: Workload
  @State private var expanded = Set<String>()
  @State private var filteredExpansion: [String: Bool] = [:]
  @State private var query = ""

  private struct Family: Identifiable {
    let id: String
    let scope: String
    let title: String
    var helpers: [Helper] = []
    var memory: UInt64 = 0
    var cpu: Double = 0
    var warning: String?
    var processes = 0
    var threads: Int? = 0
    var lowCPU = 0

    mutating func add(_ helper: Helper) {
      helpers.append(helper)
      memory += helper.memory
      cpu += helper.cpu
      processes += helper.members.count
      if let current = threads, let count = helper.threads {
        threads = current + count
      } else {
        threads = nil
      }
      if warning == nil, let alert = helper.warning {
        warning = helper.alert.map { "PID \(String($0.pid)) · \(alert)" } ?? alert
      }
      if helper.quiet && helper.warning == nil { lowCPU += 1 }
    }

    var detail: String {
      var parts = ["\(processes) process\(processes == 1 ? "" : "es")"]
      if let threads { parts.append("\(threads) OS thread\(threads == 1 ? "" : "s")") }
      return parts.joined(separator: " · ")
    }
  }

  private func families(_ helpers: [Helper], titles: [UUID: String], term: String) -> [Family] {
    var buckets: [String: Family] = [:]
    let pid: Int32?
    if case .process(let target) = SearchTarget(term.lowercased()[...]) {
      pid = target
    } else {
      pid = Int32(term)
    }
    let exact = pid.flatMap { pid in helpers.first { $0.members.contains { $0.pid == pid } } }
    for helper in helpers {
      if let exact, exact.id != helper.id { continue }
      let thread = helper.threadID
      let scope =
        thread.map { titles[$0] ?? "Thread " + String($0.uuidString.suffix(6)).lowercased() }
        ?? (w.sharedHost ? "Shared" : "")
      let title = helper.title
      let key = (thread?.uuidString ?? "") + "/" + title
      if !term.isEmpty && exact == nil {
        guard
          title.localizedCaseInsensitiveContains(term)
            || scope.localizedCaseInsensitiveContains(term)
            || thread?.uuidString.localizedCaseInsensitiveContains(term) == true
            || helper.members.contains(where: {
              String($0.pid).contains(term) || $0.cwd.localizedCaseInsensitiveContains(term)
                || $0.program.summary.localizedCaseInsensitiveContains(term)
            })
        else { continue }
      }
      buckets[key, default: Family(id: key, scope: scope, title: title)].add(helper)
    }
    return buckets.values.sorted { a, b in
      if (a.warning != nil) != (b.warning != nil) { return a.warning != nil }
      if a.scope != b.scope { return a.scope < b.scope }
      if a.memory != b.memory { return a.memory > b.memory }
      return (a.title, a.id) < (b.title, b.id)
    }
  }

  var body: some View {
    let helpers = w.helpers
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let sessions = store.showConversations ? store.threads.filter { $0.host == w.id } : []
    var titles = store.showConversations ? w.conversations : [:]
    for session in sessions { titles[session.id] = session.name }
    let groups = families(helpers, titles: titles, term: term)
    let count = groups.reduce(0) { $0 + $1.helpers.count }
    let lowCPU = groups.reduce(0) { $0 + $1.lowCPU }
    let jobs = store.all.filter {
      $0.root.parent == w.root.pid && ($0.section == .commands || $0.section == .servers)
    }
    return VStack(alignment: .leading, spacing: 9) {
      if let session = w.session {
        if let name = session.name { Text(name).fontWeight(.medium).lineLimit(2) }
        HStack {
          Text("Session " + String(session.id.uuidString.suffix(6)).lowercased()).textSelection(
            .enabled)
          Spacer()
          if let status = session.status, let updated = session.updated {
            Text("Reported \(status) \(updated.formatted(.relative(presentation: .named)))")
              .foregroundStyle(.secondary)
          }
        }
      }
      if w.sharedHost && !sessions.isEmpty {
        HStack {
          Label(
            "\(sessions.count) Codex thread\(sessions.count == 1 ? "" : "s")",
            systemImage: "bubble.left.and.bubble.right"
          )
          .fontWeight(.medium)
          Spacer()
          Button("View Sessions") {
            store.page = .sessions
            store.search = ""
            store.threadFilter = .all
            store.filter = "Codex"
            store.collapsed.remove("threads")
          }.buttonStyle(.link)
        }
      }
      if !jobs.isEmpty {
        DisclosureGroup("\(jobs.count) separate job\(jobs.count == 1 ? "" : "s")") {
          ForEach(jobs) { job in
            LinkedJobRow(store: store, job: job).padding(.vertical, 3)
          }
        }
      }
      if !helpers.isEmpty {
        Divider()
        HStack {
          Text("\(count) helper\(count == 1 ? "" : "s")").font(.system(size: 13, weight: .semibold))
          if lowCPU > 0 {
            Text("· \(lowCPU) low CPU").foregroundStyle(.secondary)
              .help("Each process stayed below 0.5% CPU for at least three minutes.")
          }
          Spacer(minLength: 4)
          Text(memoryText(groups.reduce(0) { $0 + $1.memory })).fontWeight(.medium)
        }.monospacedDigit().lineLimit(1)
        if w.sharedHost && helpers.contains(where: { $0.threadID == nil }) {
          Text("Shared helpers have no verified thread ID. They stay attached to this host.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if helpers.count > 8 || !query.isEmpty {
          TextField("Filter by tool, thread, folder or PID", text: $query).textFieldStyle(
            .roundedBorder
          )
          .overlay(alignment: .trailing) {
            if !query.isEmpty {
              Button {
                query = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
              }
              .buttonStyle(.plain).foregroundStyle(.secondary).padding(.trailing, 6)
              .accessibilityLabel("Clear helper filter")
            }
          }
          .onChange(of: query) { filteredExpansion.removeAll() }
        }
        LazyVStack(alignment: .leading, spacing: 9) {
          ForEach(groups) { family in
            familyRow(family, filtering: !term.isEmpty, single: count == 1)
          }
        }
        if groups.isEmpty { Text("No matching helpers").foregroundStyle(.secondary) }
        Divider()
      }
    }
  }

  @ViewBuilder private func familyRow(_ family: Family, filtering: Bool, single: Bool) -> some View
  {
    let open = filtering ? (filteredExpansion[family.id] ?? single) : expanded.contains(family.id)
    Button {
      if filtering {
        filteredExpansion[family.id] = !open
      } else if open {
        expanded.remove(family.id)
      } else {
        expanded.insert(family.id)
      }
    } label: {
      HStack(spacing: 7) {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
          .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 11)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 5) {
            Text(family.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            if family.helpers.count > 1 {
              Text("×\(family.helpers.count)").foregroundStyle(.secondary)
            }
          }
          HStack(spacing: 4) {
            if !family.scope.isEmpty {
              Text(family.scope).truncationMode(.middle).help(family.scope)
              Text("·")
            }
            if let alert = family.warning {
              Text(alert).foregroundStyle(
                .orange
              ).layoutPriority(1)
            } else {
              Text(family.detail).layoutPriority(1)
            }
          }.font(.system(size: 11)).lineLimit(1).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Text(String(format: "%.1f%%", family.cpu)).foregroundStyle(.secondary)
        Text(memoryText(family.memory)).frame(width: 64, alignment: .trailing)
      }.monospacedDigit().contentShape(.rect).padding(.vertical, 3)
    }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
    if open {
      ForEach(family.helpers) { helper in
        VStack(alignment: .leading, spacing: 2) {
          let path = (helper.root.cwd as NSString).abbreviatingWithTildeInPath
          Text(path.isEmpty ? "PID \(String(helper.root.pid))" : path).lineLimit(1).truncationMode(
            .head
          )
          .foregroundStyle(.secondary).font(.system(size: 11)).help(path)
          ForEach(helper.members, id: \.identity) { p in
            ProcessLine(store: store, w: w, p: p)
              .background(
                String(p.pid) == query ? Color.accentColor.opacity(0.13) : Color.clear,
                in: .rect(cornerRadius: 5))
          }
        }.padding(7).background(.fill.quaternary, in: .rect(cornerRadius: 9))
      }
    }
  }
}
