import AppKit
import BollardCore
import SwiftUI

enum Theme {
  static let width: Double = 458
  static let height: Double = 658
  static let radius: Double = 24

  static func tint(_ w: Workload) -> Color {
    switch w.section {
    case .agents: return w.kind.name == "Claude Code" ? .orange : .indigo
    case .apps: return .indigo
    case .system: return .gray
    case .servers, .background, .commands:
      if w.kind.name == "Wrangler" { return .orange }
      if w.kind.name == "Node.js" { return .green }
      if w.kind.name == "Python" { return .blue }
      switch w.kind.icon {
      case "cylinder.split.1x2": return .purple
      case "sparkles": return .pink
      case "bolt": return .indigo
      case "cup.and.saucer": return .orange
      case "puzzlepiece.extension", "arrow.left.arrow.right", "shippingbox": return .teal
      default: return w.section == .servers ? .blue : .teal
      }
    }
  }
}

struct Panel: View {
  @Bindable var store: Store
  @FocusState private var searchFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.colorScheme) private var scheme
  /// Absent where the panel is drawn on its own, as in renders.
  @Environment(PanelZoom.self) private var zoom: PanelZoom?

  var body: some View {
    let inspecting = store.inspecting.flatMap(store.workload)
    let covered =
      store.welcoming || inspecting != nil || store.plan != nil || store.conversation != nil
    // An inspector pushes the page aside rather than fading over it. Two translucent layers on the
    // glass would show both texts at once mid-transition.
    let pushed = !store.welcoming && store.plan == nil && covered
    ZStack {
      VStack(spacing: 0) {
        if store.showStats && store.page != .previews { Vitals(store: store) }
        searchBar
        if let filter = store.filter { activeFilter(filter) }
        DiscoveryHints(store: store)
        if store.page == .review { reviewOptions }
        if store.metric == .cpu || store.metric == .memory { MetricScope(store: store) }
        if store.metric == .cpu, let load = store.system?.oneMinuteLoad {
          HStack {
            Text("1 min load \(load, format: .number.precision(.fractionLength(1)))")
            Spacer()
            Text("\(ProcessInfo.processInfo.activeProcessorCount) logical cores")
          }.font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            .padding(.horizontal, 19).padding(.vertical, 4)
        }
        if store.metric == .memory, let s = store.system {
          HStack {
            if let pressure = s.pressure {
              Label(pressure.label + " pressure", systemImage: "memorychip")
                .foregroundStyle(
                  pressure == .critical ? Color.red : pressure == .warning ? .orange : .secondary)
            } else {
              Text(memoryText(s.memoryTotal) + " installed")
            }
            Spacer()
            Text(memoryText(s.compressed) + " compressed")
            if let swap = s.swap {
              Spacer()
              Text(memoryText(swap) + " swap")
            }
          }.font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            .padding(.horizontal, 19).padding(.vertical, 4)
        }
        if store.page == .previews {
          Previews(store: store).task(id: store.refreshCaptures) {
            guard store.visible, store.showCaptures else { return }
            let items = await Task.detached(priority: .utility) {
              #if DEBUG
                if isHarness,
                  let root = ProcessInfo.processInfo.environment["BOLLARD_RENDER_CAPTURES"]
                {
                  return ProjectCaptures.recent(root: URL(fileURLWithPath: root, isDirectory: true))
                }
              #endif
              return ProjectCaptures.recent()
            }.value
            if !Task.isCancelled, store.visible, store.showCaptures, store.captures != items {
              store.captures = items
            }
          }.task(id: store.refreshShelf) {
            guard store.visible else { return }
            do {
              let items = try await Task.detached(priority: .utility) { try PreviewShelf.list() }
                .value
              if !Task.isCancelled && store.shelf != items { store.shelf = items }
            } catch { store.notice = error.localizedDescription }
            guard store.showConversations, !isHarness else { return }
            let reader = store.agentReader
            let next = await Task.detached(priority: .utility) {
              var updated = reader
              updated.update()
              return updated
            }.value
            guard !Task.isCancelled, store.visible, store.showConversations else { return }
            store.agentReader = next
            if store.agentVisits != next.visits { store.agentVisits = next.visits }
            if store.agentShots != next.shots { store.agentShots = next.shots }
          }
        } else if store.showsProcesses {
          ProcessList(store: store).id(store.metric)
        } else {
          WorkList(store: store)
        }
        if store.page == .review { cleanupBar }
        PageBar(store: store)
      }
      .visualEffect { page, proxy in page.offset(x: pushed ? -proxy.size.width : 0) }
      .opacity(covered && !pushed ? 0 : 1).allowsHitTesting(!covered).accessibilityHidden(covered)
      if store.welcoming {
        Welcome(store: store).transition(.opacity)
      } else if let plan = store.plan {
        Confirmation(store: store, plan: plan).transition(.opacity)
      } else if let w = inspecting {
        Detail(store: store, w: w).id(w.id).transition(
          reduceMotion ? .identity : .move(edge: .trailing))
      } else if let thread = store.conversation {
        ThreadDetail(store: store, root: thread).id(thread.id)
          .transition(reduceMotion ? .identity : .move(edge: .trailing))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipShape(.rect(cornerRadius: Theme.radius))
    .background(
      Color(nsColor: .windowBackgroundColor)
        .opacity(
          reduceTransparency ? 1 : contrast == .increased ? 0.88 : scheme == .dark ? 0.57 : 0.62),
      in: .rect(cornerRadius: Theme.radius)
    )
    .animation(reduceMotion ? nil : .snappy(duration: 0.21, extraBounce: 0), value: inspecting?.id)
    .animation(
      reduceMotion ? nil : .snappy(duration: 0.21, extraBounce: 0), value: store.inspectingThread
    )
    .overlay(alignment: .bottom) {
      if let message = store.error ?? store.notice, store.plan == nil {
        HStack(spacing: 8) {
          Image(
            systemName: store.error == nil ? "info.circle.fill" : "exclamationmark.triangle.fill")
          Text(message).font(.system(size: 12)).lineLimit(4)
          Spacer(minLength: 4)
          Button {
            store.notice = nil
            store.error = nil
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
          }.buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.regularMaterial, in: .rect(cornerRadius: 13))
        .shadow(color: .black.opacity(0.13), radius: 5, y: 1)
        .padding(.horizontal, 14).padding(.bottom, inspecting == nil ? 60 : 64)
        .task(id: store.notice) {
          guard store.error == nil else { return }
          try? await Task.sleep(for: .seconds(4))
          if !Task.isCancelled { store.notice = nil }
        }
      }
    }
    .onChange(of: store.opened, initial: true) { searchFocused = !covered }
    .onChange(of: store.focusRequest) { searchFocused = true }
    .onChange(of: covered) { searchFocused = !covered }
  }

  private var searchBar: some View {
    HStack(spacing: 8) {
      HStack(spacing: 7) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField(searchHint, text: $store.search)
          .textFieldStyle(.plain).focused($searchFocused).onSubmit { store.activate() }
          .accessibilityLabel("Search")
        if !store.search.isEmpty {
          Button {
            store.search = ""
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
          }.buttonStyle(.plain).accessibilityLabel("Clear search")
        }
        if !store.showsProcesses
          && (store.page != .previews || store.origins.count > 1 || store.filter != nil)
        {
          Menu {
            if store.page != .previews {
              Picker("Sort by", selection: $store.sort) {
                ForEach(WorkloadSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
              }
              Divider()
            }
            Section("Started by") {
              Button {
                store.filter = nil
              } label: {
                if store.filter == nil {
                  Label("Everyone", systemImage: "checkmark")
                } else {
                  Text("Everyone")
                }
              }
              ForEach(store.origins, id: \.name) { origin in
                Button {
                  store.filter = origin.name
                } label: {
                  let title = "\(origin.name)  \(origin.count)"
                  if store.filter == origin.name {
                    Label(title, systemImage: "checkmark")
                  } else {
                    Text(title)
                  }
                }
              }
            }
          } label: {
            Image(
              systemName: store.filter == nil
                ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"
            )
            .font(.system(size: 15, weight: .medium)).frame(width: 24, height: 28)
          }.menuButton("Filter and sort")
        }
      }
      .font(.system(size: 13)).padding(.leading, 11).padding(.trailing, 7).frame(height: 32)
      .background(.fill.quaternary, in: .capsule)
      Menu {
        options
      } label: {
        Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
          .frame(width: 32, height: 32).background(.fill.quaternary, in: .circle)
      }.menuButton("Bollard settings and actions")
    }.padding(.horizontal, 14).padding(.top, store.showStats && store.page != .previews ? 0 : 14)
      .padding(.bottom, 6)
  }

  private var searchHint: String {
    if store.showsProcesses { return "Search processes by name or PID" }
    switch store.page {
    case .previews: return "Search previews or paste a local URL"
    case .sessions: return "Search conversations, tools or PID"
    case .projects: return "Search projects, branches and jobs"
    case .review: return "Search jobs and helpers"
    case .activity: return "Search by name, port, PID or branch"
    }
  }

  private func activeFilter(_ name: String) -> some View {
    HStack {
      Button {
        store.filter = nil
      } label: {
        Label("Started by \(name)", systemImage: "xmark.circle.fill")
      }
      .buttonStyle(.plain).foregroundStyle(.tint)
      Spacer()
    }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 20).padding(.vertical, 4)
  }

  @ViewBuilder private var updateItem: some View {
    switch store.updater.state {
    case .ready(let next):
      Button("Restart to Update to \(next)") {
        store.updater.install(relaunch: true, show: true)
      }
    case .checking: Button("Checking for Updates…") {}.disabled(true)
    case .downloading(let next): Button("Downloading Bollard \(next)…") {}.disabled(true)
    default: Button("Check for Updates…") { store.checkForUpdates() }
    }
  }
  /// The ⋯ menu: what Bollard is doing, a couple of quick actions, what the panel shows, and how
  /// Bollard behaves. The site's demo draws the same menu, so change both together.
  @ViewBuilder private var options: some View {
    Text(
      "Bollard \(version)\(isPreview ? " Preview" : "")"
        + (store.scan.map {
          " · \($0.count) processes in \(String(format: "%.0f", $0.duration * 1000)) ms"
        } ?? ""))
    Button("Refresh") { store.refreshNow() }.keyboardShortcut("r")
    Button("Copy a Free Port") {
      Task {
        let start =
          Int(store.search.trimmingCharacters(in: CharacterSet(charactersIn: ":"))) ?? 3000
        if let port = await Task.detached(operation: { Ports.firstFree(from: start) }).value {
          store.copy(String(port), note: "Copied available port \(port).")
        } else {
          store.notice = "No free port in range."
        }
      }
    }
    if (store.page == .activity || store.page == .projects) && !store.showsProcesses {
      Divider()
      Button("Review Shown Servers…") { store.prepare(store.servers) }.disabled(
        store.servers.isEmpty)
      Button("Force Quit Shown Servers…") { store.prepare(store.servers, signal: .kill) }.disabled(
        store.servers.isEmpty)
    }
    Section("Show") {
      Toggle("System Graphs", isOn: $store.showStats)
      Toggle("Recent Project Screenshots", isOn: $store.showCaptures)
      Toggle("Agent Conversation Details", isOn: $store.showConversations)
      Menu("Menu Bar") {
        ForEach(Readout.allCases, id: \.self) { readout in
          Toggle(
            readout.title,
            isOn: Binding(get: { store.binding(readout) }, set: { store.set(readout, $0) }))
        }
      }
      if let zoom {
        Menu("Zoom") {
          Button("Zoom In") { zoom.step(1) }.keyboardShortcut("+").disabled(!zoom.canZoomIn)
          Button("Zoom Out") { zoom.step(-1) }.keyboardShortcut("-").disabled(!zoom.canZoomOut)
          Button("Actual Size") { zoom.reset() }.keyboardShortcut("0").disabled(zoom.level == 1)
        }
      }
    }
    Section {
      Toggle("Notify When Servers Start or Stop", isOn: $store.notify)
      Toggle("Global Shortcut \(Hotkey.description)", isOn: $store.hotkeyEnabled)
      Toggle(
        "Launch at Login",
        isOn: Binding(get: { store.launchAtLogin }, set: { store.setLoginItem($0) })
      )
      .disabled(store.loginPending)
      if store.updater.available {
        Toggle("Update Automatically", isOn: Bindable(store.updater).automatic)
      }
    }
    Divider()
    if store.updater.available { updateItem }
    Button("Quit Bollard") { NSApp.terminate(nil) }.keyboardShortcut("q")
  }

  private var reviewOptions: some View {
    let ready = store.autoCleanReady
    return HStack {
      Toggle("Include other jobs", isOn: $store.showOtherJobs)
        .toggleStyle(.checkbox).onChange(of: store.showOtherJobs) { store.marked = [] }
      Spacer()
      Button("Auto Clean…", systemImage: "sparkles") {
        store.collapsed.remove("ready")
        store.prepare(ready, automatic: true)
      }.disabled(ready.isEmpty).help("Review quiet helpers whose agent was observed exiting")
    }.controlSize(.small).padding(.horizontal, 18).padding(.vertical, 6)
  }
  private var cleanupBar: some View {
    let targets =
      store.marked.isEmpty
      ? [] : store.visibleRows.filter { store.marked.contains($0.id) && store.canMark($0) }
    return HStack {
      if targets.isEmpty {
        Label("Sessions and pinned jobs stay running", systemImage: "lock")
          .foregroundStyle(.secondary)
      } else {
        Text("\(targets.count) selected · \(memoryText(targets.reduce(0) { $0 + $1.memory }))")
        Button("Clear") { store.marked = [] }.buttonStyle(.link)
      }
      Spacer()
      Button("Stop Selected…") { store.prepare(targets) }.disabled(targets.isEmpty)
    }.font(.system(size: 11)).controlSize(.small).padding(.horizontal, 18).padding(.vertical, 8)
  }
}

extension View {
  func menuButton(_ label: String) -> some View {
    menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel(label).help(label)
  }
}

private struct PageBar: View {
  let store: Store
  @Namespace private var navigation
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @State private var hovered: Page?
  @State private var pressed: Page?
  private func symbol(_ page: Page) -> String {
    switch page {
    case .activity: "waveform.path.ecg"
    case .previews: "macwindow"
    case .sessions: "bubble.left.and.bubble.right"
    case .projects: "folder"
    case .review: "checklist"
    }
  }
  /// Selects on press rather than release, like a segmented control, so the page is already
  /// drawing when the click ends. Pressing the current page again resets it to its top.
  private func press(_ page: Page) {
    if store.page == page {
      store.search = ""
      store.filter = nil
      store.metric = nil
      store.threadFilter = .all
      store.resetSelection()
      store.focusRequest += 1
    } else {
      store.page = page
    }
  }

  var body: some View {
    let count = store.reasons.count
    HStack(spacing: 2) {
      ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, page in
        let selected = store.page == page
        let label = page == .review && count > 0 ? "Review \(count)" : page.rawValue
        VStack(spacing: 3) {
          Image(systemName: symbol(page)).font(.system(size: 15, weight: .medium))
            .symbolVariant(selected ? .fill : .none).frame(height: 17)
          Text(label).font(.system(size: 11, weight: selected ? .semibold : .medium))
            .lineLimit(1).minimumScaleFactor(0.85)
        }
        .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.74))
        .frame(maxWidth: .infinity).frame(height: 46).contentShape(.capsule)
        .background {
          if hovered == page && !selected { Capsule().fill(.fill.quaternary) }
        }
        .matchedGeometryEffect(id: page, in: navigation)
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { _ in
              guard pressed == nil else { return }
              pressed = page
              press(page)
            }
            .onEnded { _ in pressed = nil }
        )
        .onHover { inside in
          if inside { hovered = page } else if hovered == page { hovered = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { press(page) }
        .help("\(page.rawValue) · ⌘\(index + 1)")
      }
    }
    // One capsule follows the selected tab, so nothing crossfades: only its position animates.
    .background {
      Capsule().fill(Color.primary.opacity(reduceTransparency ? 0.22 : 0.13))
        .overlay { Capsule().strokeBorder(.primary.opacity(0.06)) }
        .matchedGeometryEffect(id: store.page, in: navigation, isSource: false)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2, extraBounce: 0), value: store.page)
    }
    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 10)
    .overlay(alignment: .top) { Divider().opacity(0.48).padding(.horizontal, 16) }
  }
}

private struct WorkList: View {
  let store: Store
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let reasons = store.page == .review ? store.reasons : [:]
    let groups = store.groups(reasons: reasons)
    let chats = store.conversationGroups
    let showChats = store.showConversationSection
    let recent =
      store.page == .activity && store.metric == nil && store.search.isEmpty && store.filter == nil
      ? store.recent : []
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 1) {
          Color.clear.frame(height: 1).id("top")
          let summary = store.page == .review && store.search.isEmpty && store.filter == nil
          if store.page == .activity, store.metric == nil || store.metric == .cpu,
            store.search.isEmpty, store.filter == nil, let busy = store.threadPressure
          {
            Button {
              store.select(busy.row)
            } label: {
              HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.orange)
                Text(store.name(busy.row)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(busy.counts.activeLabel + " threads").monospacedDigit().foregroundStyle(
                  .secondary)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
              }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(
                .vertical, 8
              )
              .background(.orange.opacity(0.1), in: .rect(cornerRadius: 11)).contentShape(.rect)
            }.buttonStyle(.plain)
              .help(
                "This group has the most threads ready to run. Inspect it without stopping anything."
              )
          }
          if summary { ReviewSummary(store: store) }
          if showChats { Conversations(store: store, groups: chats) }
          if groups.isEmpty && recent.isEmpty && !showChats && !summary { empty }
          ForEach(groups) { group in
            HStack(spacing: 0) {
              groupHeader(group, count: group.rows.count)
              if let thread = group.t3, thread.link != nil {
                Button {
                  store.openT3(thread)
                } label: {
                  Image(systemName: "arrow.up.right.circle").font(.system(size: 14))
                    .frame(width: 29, height: 27)
                }.buttonStyle(.plain).help("Open this conversation in T3 Code")
                  .accessibilityLabel("Open in T3 Code")
              }
              if store.page == .projects {
                let sites = group.rows.filter { $0.url != nil }
                if let first = sites.first {
                  if sites.count == 1 && first.pagePorts.count == 1 {
                    Button("Preview", systemImage: "macwindow") {
                      store.openSite(first, inBrowser: false)
                    }.controlSize(.small).fixedSize().help("Preview \(first.jobTitle)")
                  } else {
                    Menu {
                      ForEach(sites) { site in
                        ForEach(site.pagePorts, id: \.self) { port in
                          Button("\(site.jobTitle) · :\(String(port))") {
                            store.openSite(site, port: port, inBrowser: false)
                          }
                        }
                      }
                    } label: {
                      Label("Previews", systemImage: "macwindow")
                    }
                    .controlSize(.small).fixedSize()
                  }
                }
                Menu {
                  if let directory = group.directory {
                    Button("Open in Finder", systemImage: "folder") {
                      NSWorkspace.shared.open(URL(fileURLWithPath: directory))
                    }
                    Button("Copy Directory", systemImage: "doc.on.doc") { store.copy(directory) }
                    Divider()
                  }
                  let targets = group.rows.filter(store.canMark)
                  Button("Review \(targets.count) Jobs…") { store.prepare(targets) }.disabled(
                    targets.isEmpty || !group.open)
                } label: {
                  Image(systemName: "ellipsis.circle").font(.system(size: 14)).frame(
                    width: 29, height: 27)
                }.menuButton("Project actions for \(group.title)")
              }
            }
            if group.open {
              let duplicates = Dictionary(
                grouping: group.rows.filter { $0.ports.isEmpty },
                by: { Row.label(for: $0, store: store) }
              ).filter { $0.value.count > 1 }
              ForEach(group.rows) { w in
                Row(
                  store: store, w: w, reason: reasons[w.id],
                  showPID: duplicates[Row.label(for: w, store: store)] != nil
                ).id(w.id)
              }
            }
          }
          if !recent.isEmpty {
            let group = Group(
              id: "Recent", title: "Recent", rows: [], open: !store.collapsed.contains("Recent"))
            groupHeader(group, count: recent.count)
            if group.open { ForEach(recent) { RecentRow(store: store, server: $0) } }
          }
        }.padding(.horizontal, 9).padding(.bottom, 8)
      }
      .frame(maxHeight: .infinity)
      .onScrollPhaseChange { _, phase in store.scrolling = phase.isScrolling }
      .onScrollGeometryChange(for: Int.self) {
        Int($0.contentOffset.y / 8)
      } action: { _, _ in
        store.lastMovement = .now
      }
      .onChange(of: store.scrollRequest) { proxy.scrollTo("top", anchor: .top) }
      .onChange(of: store.selectedThread) { _, id in
        if let id, store.inspectingThread == nil { proxy.scrollTo(id) }
      }
      .onChange(of: store.selected) { _, id in
        if let id, store.inspecting == nil { proxy.scrollTo(id) }
      }
    }
  }

  private func groupHeader(_ group: Group, count: Int) -> some View {
    Button {
      if store.metric != nil {
        store.metric = nil
      } else {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { store.toggle(group.id) }
      }
    } label: {
      HStack(spacing: 6) {
        if store.page == .projects {
          Image(systemName: group.id == "project:shared" ? "lock.fill" : "folder.fill")
            .foregroundStyle(.blue)
        }
        Text(group.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(
          .middle)
        Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
        Spacer()
        if let detail = group.detail { Text(detail).foregroundStyle(.secondary) }
        if store.metric == .network {
          Image(systemName: "xmark.circle.fill").font(.system(size: 14))
        } else if store.metric == nil && store.search.isEmpty {
          Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            .rotationEffect(.degrees(group.open ? 90 : 0))
        }
      }.font(.system(size: 11, weight: .medium)).foregroundStyle(.primary.opacity(0.74))
        .padding(.horizontal, 10).frame(height: 28).contentShape(.rect)
    }
    .buttonStyle(.plain).accessibilityLabel("\(group.title), \(count)")
    .allowsHitTesting(store.metric == .network || (store.metric == nil && store.search.isEmpty))
    .help(group.directory ?? group.title)
  }

  @ViewBuilder private var empty: some View {
    if store.scan == nil && store.error == nil {
      ProgressView("Reading processes…").controlSize(.small).padding(.top, 55)
    } else {
      let filtered = !store.search.isEmpty || store.filter != nil
      let reviewing = store.page == .review
      VStack(spacing: 8) {
        Image(
          systemName: filtered ? "magnifyingglass" : reviewing ? "checkmark.circle" : "moon.zzz"
        )
        .font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
        Text(filtered ? "No matches" : reviewing ? "Nothing needs review" : "Nothing running")
          .font(.system(size: 14, weight: .semibold))
        if filtered {
          Button("Clear Search and Filters") {
            store.search = ""
            store.filter = nil
          }.buttonStyle(.link)
        } else if reviewing {
          Text("Bollard watches for abandoned helpers, duplicate jobs and sustained activity.")
            .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 250)
        }
      }.font(.system(size: 12)).padding(.top, 64).frame(maxWidth: .infinity)
    }
  }
}

private struct RecentRow: View {
  let store: Store
  let server: RecentServer
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "clock.arrow.circlepath").font(.system(size: 16)).frame(width: 30)
      VStack(alignment: .leading, spacing: 2) {
        Text(server.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
        Text(
          "\(server.kind) · \(server.ports.prefix(2).map { ":\($0)" }.joined(separator: " ")) · \(server.lastSeen.formatted(.relative(presentation: .named)))"
        )
        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      Button("Forget") { store.forget(server) }.buttonStyle(.plain).foregroundStyle(.secondary)
      Button("Launch") { store.launch(server) }.controlSize(.small)
    }.padding(.horizontal, 10).frame(height: 46).help(server.command)
  }
}
