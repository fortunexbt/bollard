import AppKit
import BollardCore
import SwiftUI

/// Everything a right-click offers, and the detail view's overflow menu.
struct WorkloadMenu: View {
  var store: Store
  var w: Workload
  var body: some View {
    if w.section == .apps {
      if w.detail != "Menu bar app" {
        Button("Bring to Front", systemImage: "macwindow.on.rectangle") { store.bringForward(w) }
      }
      if let bundle = w.root.outerBundle {
        Button("Show in Finder", systemImage: "folder") {
          NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: bundle)])
        }
      }
      Divider()
    }
    if store.showConversations, let t3 = w.t3, t3.link != nil {
      Button("Open Conversation in T3 Code") { store.openT3(t3) }
    }
    if let thread = store.linkedConversation(for: w) {
      Button("Open Conversation in Codex") { store.openChat(thread) }
      Button("Copy Conversation Link") { store.copyConversationLink(thread) }
    }
    if let link = store.claudeLink(for: w) {
      Button("Open in Claude") { store.openClaude(link) }
    }
    if store.page == .review && store.canMark(w) {
      Button("Review Stop…") { store.prepare([w]) }
      Divider()
    } else if store.canControl(w) {
      Button(w.section == .apps ? "Quit \(store.name(w))" : "Stop") { store.arm(w, .terminate) }
      if w.section != .apps && w.section != .agents {
        Button("Interrupt (Ctrl-C)") { store.arm(w, .interrupt) }
      }
      Button("Force Quit…") { store.arm(w, .kill) }
      if w.launchdLabel != nil && w.controller == nil && w.section != .agents && w.section != .apps
      {
        Button(w.brewService.map { "brew services stop \($0)" } ?? "Unload from launchd") {
          store.request(.unload, for: w)
        }
      }
      if w.restartReason == nil && w.section != .agents {
        Button("Restart in Terminal…") { store.request(.restart, for: w) }
      }
      Divider()
    }
    ForEach(w.pagePorts, id: \.self) { port in
      Button("Open localhost:\(String(port))") { store.openSite(w, port: port) }
      Button("Preview :\(String(port)) in WebKit") {
        store.openSite(w, port: port, inBrowser: false)
      }
    }
    if place {
      Menu("Open Project In") {
        Button("Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: w.lead.cwd)) }
        ForEach(Launcher.editors, id: \.self) { name in
          Button(name) { Launcher.openIn(name, w.lead.cwd) }
        }
        Divider()
        ForEach(Launcher.agents, id: \.path) { agent in
          Button("\(agent.name) Here") { store.agentHere(agent.path, w) }
        }
      }
    }
    Divider()
    Button(store.pinned(w) ? "Unpin" : "Pin to Top") { store.togglePin(w) }
    Button("Rename…") { store.beginRename(w) }
    Divider()
    Button("Copy for Agent") {
      store.copy(
        Launcher.agentContext(w, displayName: store.name(w)),
        note: "Summary copied. Paste it into your agent.")
    }
    if w.lead.canCopyCommand { Button("Copy Command") { store.copy(w.lead.command) } }
    if place { Button("Copy Directory") { store.copy(w.lead.cwd) } }
    if let url = w.url {
      Button("Copy URL") { store.copy(url.absoluteString) }
      Button("Copy curl") { store.copy("curl -i \(url.absoluteString)/") }
    }
    Button("Copy PID") { store.copy("\(w.root.pid)") }
  }
  private var place: Bool { !w.lead.cwd.isEmpty && w.lead.cwd != "/" && w.section != .system }
}

struct Detail: View {
  @Bindable var store: Store
  let w: Workload
  @FocusState private var renameFocused: Bool
  @State private var showEndpoints = false
  @State private var showProcesses = false
  @State private var processQuery = ""
  @State private var processLimit = 24
  @State private var showCommand = false

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Button {
          store.back()
        } label: {
          Image(systemName: "chevron.left").frame(width: 19, height: 22)
        }
        .buttonStyle(.borderless).accessibilityLabel("Back").help("Back · Esc")
        Tile(w: w)
        VStack(alignment: .leading, spacing: 2) {
          Text(store.name(w)).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            .truncationMode(.middle)
          Text("\(w.kind.name) · PID \(String(w.root.pid)) · \(uptimeText(w.uptime))")
            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
        Button {
          store.togglePin(w)
        } label: {
          Image(systemName: store.pinned(w) ? "pin.fill" : "pin").frame(width: 22, height: 26)
        }.buttonStyle(.plain).help("Pin · ⌘P").accessibilityLabel(store.pinned(w) ? "Unpin" : "Pin")
        Menu {
          WorkloadMenu(store: store, w: w)
        } label: {
          Image(systemName: "ellipsis.circle").font(.system(size: 18)).frame(width: 25, height: 28)
        }.menuButton("More actions")
      }.padding(.horizontal, 16).padding(.vertical, 14)
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 13) {
          if store.renaming == w.id { rename }
          if !w.members.isEmpty { resources }
          if let counts = w.threads {
            HStack(spacing: 5) {
              Image(systemName: "cpu")
              Text(
                "\(counts.activeLabel) of \(counts.total)\(counts.complete ? "" : "+") OS threads"
              )
              .monospacedDigit()
              if !counts.complete { Text("· Partial sample").foregroundStyle(.secondary) }
            }.foregroundStyle(counts.busy ? Color.orange : Color.secondary)
              .help(
                "A runnable thread is using or waiting for CPU time. Counts are sampled across the group."
              )
          }
          if let alert = store.threadSurge, alert.owner == w.id, let date = store.scan?.date,
            alert.observed != date
          {
            Label(alert.summary(at: date), systemImage: "waveform.path.ecg").foregroundStyle(
              .orange)
          }
          if let device = w.simulator {
            Button("Preview Simulator", systemImage: "iphone") { store.openSimulator(device) }
          }
          if w.section == .agents && w.members.count > 1 {
            let resident = w.members.allSatisfy({ $0.resident != nil })
            Text(
              resident
                ? "\(memoryText(w.resident)) resident. Footprint includes compressed and swapped memory."
                : "Footprint includes compressed and swapped memory."
            )
            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(
              horizontal: false, vertical: true
            )
            .help("Resident sizes can count the same page in several processes.")
          }
          if let warning = w.sessionWarning {
            Label(warning, systemImage: "waveform.path.ecg").foregroundStyle(.orange).fontWeight(
              .medium)
          }
          if let blocked = w.blocked {
            Label(blocked, systemImage: "lock.fill").foregroundStyle(.secondary)
          } else {
            ForEach(w.cautions, id: \.self) { note in
              Label(note, systemImage: "info.circle").foregroundStyle(.secondary)
            }
          }
          if let message = store.messages[w.id] {
            Text(message).foregroundStyle(.orange).textSelection(.enabled)
          }
          if store.showConversations, let thread = w.t3 {
            HStack(spacing: 8) {
              Image(systemName: "bubble.left.and.text.bubble.right").foregroundStyle(.tint)
              VStack(alignment: .leading, spacing: 3) {
                Text(thread.title ?? thread.source).fontWeight(.medium).lineLimit(2)
                Text(
                  [
                    thread.title == nil ? nil : thread.source, thread.provider, thread.phase,
                    thread.branch,
                  ]
                  .compactMap { $0 }.joined(separator: " · ")
                ).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
              }
              Spacer(minLength: 0)
              if thread.link != nil {
                Button("Open in T3 Code") { store.openT3(thread) }.controlSize(.small)
              }
            }
          }
          if let thread = store.linkedConversation(for: w) {
            HStack(spacing: 8) {
              Image(systemName: thread.symbol).foregroundStyle(thread.tint)
              VStack(alignment: .leading, spacing: 3) {
                Text(thread.name).fontWeight(.medium).lineLimit(2)
                Text("Codex · " + thread.turnLabel).font(.system(size: 11)).foregroundStyle(
                  .secondary)
              }
              Spacer(minLength: 0)
              Button("Open in Codex") { store.openChat(thread) }.controlSize(.small)
            }
          }
          if let link = store.claudeLink(for: w), let session = w.session {
            HStack(spacing: 8) {
              Image(systemName: "sparkles").foregroundStyle(.orange)
              VStack(alignment: .leading, spacing: 3) {
                Text(link.title ?? session.name ?? "Claude Code session").fontWeight(.medium)
                  .lineLimit(2)
                Text("Claude Code · " + session.statusLabel).font(.system(size: 11))
                  .foregroundStyle(.secondary)
              }
              Spacer(minLength: 0)
              Button("Open in Claude") { store.openClaude(link) }.controlSize(.small)
            }
          }
          if w.section == .agents { SessionDetail(store: store, w: w) }
          facts
          if w.lead.canCopyCommand {
            DisclosureGroup("Command", isExpanded: $showCommand) {
              Text(w.lead.command).font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .padding(9).background(.fill.quaternary, in: .rect(cornerRadius: 9))
            }.fontWeight(.medium)
          }
          if !w.listeners.isEmpty {
            let count = w.endpoints.count
            DisclosureGroup(
              "\(count) listening endpoint\(count == 1 ? "" : "s")", isExpanded: $showEndpoints
            ) {
              ForEach(w.endpoints, id: \.self) { text in
                Button {
                  store.copy(text)
                } label: {
                  Text(text).font(.system(size: 11, design: .monospaced)).lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
                }.buttonStyle(.plain).help("Copy \(text)")
              }
            }
          }
          if w.section != .agents && (w.members.count > 1 || !w.excluded.isEmpty) {
            DisclosureGroup("Processes  \(w.members.count)", isExpanded: $showProcesses) {
              if w.members.count > 10 {
                TextField("Find a process or PID", text: $processQuery)
                  .textFieldStyle(.roundedBorder).padding(.bottom, 4)
                  .onChange(of: processQuery) { processLimit = 24 }
              }
              let matches = displayedMembers
              if matches.isEmpty { Text("No matching processes").foregroundStyle(.secondary) }
              ForEach(matches.prefix(processLimit), id: \.identity) { p in
                ProcessLine(store: store, w: w, p: p)
              }
              if matches.count > processLimit {
                Button(
                  "Show \(min(24, matches.count - processLimit)) More · \(matches.count - processLimit) remaining"
                ) {
                  processLimit += 24
                }.controlSize(.small)
              }
              ForEach(w.excluded, id: \.identity) { p in
                Label("\(p.base) · \(String(p.pid)) stays running", systemImage: "lock")
                  .foregroundStyle(.secondary)
              }
            }
          }
        }.font(.system(size: 12)).padding(18)
      }.onScrollPhaseChange { _, phase in store.scrolling = phase.isScrolling }
      Divider()
      actions
    }.onDisappear { store.scrolling = false }
  }

  private var resources: some View {
    HStack(spacing: 16) {
      VStack(alignment: .leading, spacing: 3) {
        Text(String(format: "%.1f%% CPU", w.cpu)).fontWeight(.medium)
        Trace(values: w.history.map(\.cpu), color: .blue, floor: 10).frame(height: 32)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(memoryText(w.memory) + " footprint").fontWeight(.medium)
        Trace(values: w.history.map { Double($0.memory) }, color: .purple).frame(height: 32)
      }
    }.monospacedDigit().help("Recent samples. CPU is measured per core.")
  }
  private var displayedMembers: [Proc] {
    let rows = w.members.filter { p in
      processQuery.isEmpty || p.comm.localizedCaseInsensitiveContains(processQuery)
        || String(p.pid).contains(processQuery)
    }
    guard w.isSimulator else { return rows }
    return rows.sorted { a, b in
      if a.runnableThreads != b.runnableThreads {
        return (a.runnableThreads ?? -1) > (b.runnableThreads ?? -1)
      }
      return a.cpu == b.cpu ? a.pid < b.pid : a.cpu > b.cpu
    }
  }
  private var facts: some View {
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
      fact("Started by") { Text(w.provenance) }
      if !(w.section == .agents && w.members.count > 1) && !w.members.isEmpty
        && w.members.allSatisfy({ $0.resident != nil })
      {
        fact("Resident") {
          Text(memoryText(w.resident) + " including shared pages")
            .help(
              "Resident sizes can count the same page in several processes. The list uses physical footprint."
            )
        }
      }
      if !w.lead.cwd.isEmpty && w.lead.cwd != "/" {
        fact("Folder") {
          Button {
            NSWorkspace.shared.open(URL(fileURLWithPath: w.lead.cwd))
          } label: {
            Text((w.lead.cwd as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(
              .head)
          }.buttonStyle(.link).help(w.lead.cwd)
        }
      }
      if let branch = w.branch { fact("Branch") { Text(branch).textSelection(.enabled) } }
      if w.section == .servers {
        fact("Ports") {
          Text(w.ports.map { String($0) }.joined(separator: ", ")).monospacedDigit().textSelection(
            .enabled)
        }
        if w.exposed {
          fact("Access") {
            Label("Listening on all interfaces", systemImage: "antenna.radiowaves.left.and.right")
              .foregroundStyle(.orange)
          }
        }
      }
    }
  }
  private func fact(_ name: String, @ViewBuilder _ value: () -> some View) -> some View {
    GridRow {
      Text(name).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
      value().frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  private var rename: some View {
    HStack {
      TextField("Display name", text: $store.renameText).textFieldStyle(.roundedBorder)
        .focused($renameFocused).onSubmit { store.commitRename(w) }
      Button("Save") { store.commitRename(w) }
      Button("Cancel") { store.renaming = nil }
    }.controlSize(.small).onAppear { renameFocused = true }
  }
  @ViewBuilder private var actions: some View {
    if let request = store.pendingAction, request.job.id == w.id {
      HStack(spacing: 8) {
        Text(request.action.detail).font(.system(size: 11)).lineLimit(2).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Button("Cancel") { store.pendingAction = nil }
        Button(request.action.title) { store.confirmAction() }
          .buttonStyle(.borderedProminent).tint(.red).fixedSize()
      }.padding(.horizontal, 16).frame(height: 55)
    } else {
      mainActions
    }
  }
  private var mainActions: some View {
    HStack(spacing: 8) {
      if w.section == .apps && w.detail != "Menu bar app" {
        Button("Show App") { store.bringForward(w) }
      }
      if w.url != nil, w.section == .servers {
        Button("Preview", systemImage: "macwindow") { store.openSite(w, inBrowser: false) }
      }
      Button("Copy for Agent") { store.copy(Launcher.agentContext(w, displayName: store.name(w))) }
      Spacer(minLength: 0)
      if store.page == .review && store.canMark(w) {
        Button("Review Stop…") { store.prepare([w]) }
      } else if !store.canControl(w) {
        Label("Inspect only", systemImage: "lock.fill").foregroundStyle(.secondary).font(
          .system(size: 12))
      } else if let armed = store.armed, armed.id == w.id {
        Button("Cancel") { store.armed = nil }
        Button(w.actionTitle(armed.signal) + "?") { store.arm(w, armed.signal) }
          .buttonStyle(.borderedProminent).tint(.red)
      } else if store.acting.contains(w.id) {
        ProgressView().controlSize(.small)
      } else {
        if w.restartReason == nil && w.section != .agents {
          Button("Restart") { store.request(.restart, for: w) }.help("Restart in Terminal")
        }
        let signal: Signal = store.lingering.contains(w.id) ? .kill : .terminate
        Button(w.actionTitle(signal)) { store.arm(w, signal) }.help("Stop · ⌘⌫")
      }
    }.controlSize(.regular).padding(.horizontal, 16).frame(height: 55)
  }
}

struct ProcessLine: View {
  let store: Store
  let w: Workload
  let p: Proc
  var body: some View {
    HStack(spacing: 8) {
      Text(String(p.pid)).foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
      Text(p.publicSummary).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 0)
      if p.activity.warning != nil {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      }
      if w.isSimulator, let running = p.runnableThreads, running > 0 {
        Text("\(running) runnable").foregroundStyle(.tint)
      }
      Text(String(format: "%.0f%%", p.cpu)).foregroundStyle(.secondary)
      Text(memoryText(p.memory)).foregroundStyle(.secondary)
      Menu {
        Button("Copy PID") { store.copy(String(p.pid)) }
        if p.canCopyCommand { Button("Copy Command") { store.copy(p.command) } }
        if store.canControl(w) && w.controller == nil && w.section != .agents && w.section != .apps
        {
          Divider()
          Button("Stop \(String(p.pid))…") { store.request(.process(p, .terminate), for: w) }
          Button("Force Quit \(String(p.pid))…") { store.request(.process(p, .kill), for: w) }
        }
      } label: {
        Image(systemName: "ellipsis").frame(width: 20, height: 18)
      }.menuButton("Actions for process \(String(p.pid))")
    }.font(.system(size: 11)).monospacedDigit().padding(.vertical, 3)
      .help(p.activity.warning ?? p.publicSummary)
  }
}

struct Confirmation: View {
  let store: Store
  let plan: StopPlan
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(
        plan.automatic ? "Auto Clean" : "Review selection",
        systemImage: plan.automatic ? "sparkles" : "checklist"
      )
      .font(.system(size: 18, weight: .semibold))
      Text(
        plan.automatic
          ? "These helpers lost their agent, stayed quiet for a minute and have no listeners. Bollard will check again before stopping them."
          : plan.signal == .kill
            ? "Force Quit ends these processes immediately. Unsaved work may be lost."
            : "Only the listed jobs and their subprocesses will receive a stop request."
      )
      .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(
        horizontal: false, vertical: true)
      Divider()
      ScrollView {
        LazyVStack(spacing: 10) {
          ForEach(plan.targets) { w in
            HStack(spacing: 10) {
              Tile(w: w)
              VStack(alignment: .leading, spacing: 3) {
                Text(store.name(w)).fontWeight(.medium)
                Text("\(w.jobTitle) · PID \(String(w.root.pid))").font(.system(size: 11))
                  .foregroundStyle(.secondary)
              }.lineLimit(1)
              Spacer()
              Text(memoryText(w.memory)).monospacedDigit()
            }
          }
        }
      }
      Divider()
      HStack {
        Text("\(plan.targets.reduce(0) { $0 + $1.members.count }) processes").foregroundStyle(
          .secondary)
        Spacer()
        Button("Cancel") { store.plan = nil }
        Button("\(plan.signal.rawValue) \(plan.targets.count)") { store.confirmPlan() }
          .buttonStyle(.borderedProminent).tint(.red)
      }
    }.padding(20)
  }
}
