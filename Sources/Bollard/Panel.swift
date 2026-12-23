import AppKit
import BollardCore
import SwiftUI
import UniformTypeIdentifiers

enum Theme {
  static let width: Double = 458
  static let height: Double = 658
  /// The smallest panel the layout holds together at.
  static let minWidth: Double = 400
  static let minHeight: Double = 480
  /// Past this width the tab bar lifts into a floating dock, and past the next an inspector opens
  /// beside the list instead of over it.
  static let dockWidth: Double = 620
  static let splitWidth: Double = 780
  /// The list's width while an inspector sits beside it.
  static let listWidth: Double = 420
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
  /// The layout the panel's width calls for, kept as a step rather than a number so a live
  /// resize redraws the panel only when it crosses a threshold.
  @State private var breadth = Breadth.narrow
  @State private var dock = DockMotion()
  private enum Breadth: Int {
    case narrow, dock, split
    /// The step for `width`, coming from `self`. A step is left 16 points below where it was
    /// entered, so a resize that wavers around a threshold never flickers between layouts.
    func next(_ width: Double) -> Breadth {
      let slack: Double = rawValue > Breadth.narrow.rawValue ? 16 : 0
      let split = Theme.splitWidth - (self == .split ? slack : 0)
      let dock = Theme.dockWidth - (self != .narrow ? slack : 0)
      return width >= split ? .split : width >= dock ? .dock : .narrow
    }
  }

  var body: some View {
    let inspecting = store.inspecting.flatMap(store.workload)
    let modal = store.welcoming || store.plan != nil
    let inspector = inspecting != nil || store.conversation != nil
    // A wide panel opens the inspector beside the list, like Mail, so you can keep picking rows.
    let side = breadth == .split && inspector && !modal
    let covered = modal || (inspector && !side)
    // An inspector pushes the page aside rather than fading over it. Two translucent layers on the
    // glass would show both texts at once mid-transition.
    let pushed = !modal && covered
    let floating = !side && breadth != .narrow
    ZStack {
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          if store.showStats && store.page != .previews {
            Vitals(store: store).overlay(alignment: .topTrailing) {
              PinButton(store: store).padding(.top, 9).padding(.trailing, 17)
            }
          }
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
            Previews(store: store, bottomInset: PageBar.floatingHeight, single: side).task(
              id: store.refreshCaptures
            ) {
              guard store.visible, store.showCaptures else { return }
              let items = await Task.detached(priority: .utility) {
                #if DEBUG
                  if isHarness,
                    let root = ProcessInfo.processInfo.environment["BOLLARD_RENDER_CAPTURES"]
                  {
                    return ProjectCaptures.recent(
                      root: URL(fileURLWithPath: root, isDirectory: true))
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
            ProcessList(store: store, bottomInset: PageBar.floatingHeight, single: side)
              .id(store.metric)
          } else {
            WorkList(
              store: store, bottomInset: store.page != .review ? PageBar.floatingHeight : 0,
              single: side)
          }
          if store.page == .review {
            cleanupBar
            Color.clear.frame(height: PageBar.height)
          }
        }
        // Lists run to the bottom edge under both bars, with the same inset, so lifting the dock
        // never lays out the list again. Docked, the strip under the bar is masked away; as the
        // dock lifts, the rows beneath it fade in.
        .contentMargins(
          .bottom, store.page != .review ? PageBar.floatingHeight : 0, for: .scrollContent
        )
        .mask { DockMask(dock: dock) }
        .overlay(alignment: .bottom) { PageBar(store: store, dock: dock) }
        .frame(width: side ? Theme.listWidth : nil)
        .visualEffect { page, proxy in page.offset(x: pushed ? -proxy.size.width : 0) }
        .opacity(covered && !pushed ? 0 : 1).allowsHitTesting(!covered).accessibilityHidden(covered)
        if side {
          Divider().opacity(0.5)
          inspectorView(inspecting, transition: .opacity)
            .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
        }
      }
      if store.welcoming {
        Welcome(store: store).transition(.opacity)
      } else if let plan = store.plan {
        Confirmation(store: store, plan: plan).transition(.opacity)
      } else if !side {
        inspectorView(inspecting, transition: reduceMotion ? .identity : .move(edge: .trailing))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background { WindowGrip() }
    .overlay(alignment: .top) { Grabber(pinned: store.pinned) }
    .onGeometryChange(for: Double.self) {
      $0.size.width
    } action: { width in
      let next = breadth.next(width)
      if next != breadth { breadth = next }
    }
    .animation(reduceMotion ? nil : .snappy(duration: 0.3, extraBounce: 0.04), value: side)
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
        .padding(.horizontal, 14).padding(.bottom, (floating ? PageBar.floatingHeight : 60) + 4)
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

  @ViewBuilder private func inspectorView(_ w: Workload?, transition: AnyTransition) -> some View {
    if let w {
      Detail(store: store, w: w).id(w.id).transition(transition)
    } else if let thread = store.conversation {
      ThreadDetail(store: store, root: thread).id(thread.id).transition(transition)
    }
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
          FilterMenu(store: store)
        }
      }
      .font(.system(size: 13)).padding(.leading, 11).padding(.trailing, 7).frame(height: 32)
      .background(.fill.quaternary, in: .capsule)
      if !(store.showStats && store.page != .previews) { PinButton(store: store) }
      OptionsMenu(store: store)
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

/// The search bar's menus are their own views, so a scan that changes their contents redraws
/// only them, not the whole panel.
private struct FilterMenu: View {
  @Bindable var store: Store

  var body: some View {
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

private struct OptionsMenu: View {
  let store: Store

  var body: some View {
    Menu {
      OptionsMenuItems(store: store)
    } label: {
      Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
        .frame(width: 32, height: 32).background(.fill.quaternary, in: .circle)
    }.menuButton("Bollard settings and actions")
  }
}

/// The ⋯ menu's items. The panel's ⋯ button and a right-click on the status item show the same menu.
struct OptionsMenuItems: View {
  @Bindable var store: Store
  @Environment(PanelZoom.self) private var zoom: PanelZoom?

  var body: some View { menu }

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
  @ViewBuilder private var menu: some View {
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
    // These open a confirmation in the panel, so the status item's menu leaves them out while it's closed.
    if store.visible && (store.page == .activity || store.page == .projects)
      && !store.showsProcesses
    {
      let servers = store.servers
      Divider()
      Button("Review Shown Servers…") { store.prepare(servers) }.disabled(servers.isEmpty)
      Button("Force Quit Shown Servers…") { store.prepare(servers, signal: .kill) }.disabled(
        servers.isEmpty)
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
      if store.customLayout {
        Button("Reset Panel Size and Order") {
          withAnimation(.snappy) { store.resetLayout() }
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
}

extension View {
  func menuButton(_ label: String) -> some View {
    menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel(label).help(label)
  }
}

/// A strip across the top that moves the panel. Floating, it shows a grabber like a window on
/// iPad; docked, the grabber appears on hover to say the panel can be torn off.
private struct Grabber: View {
  let pinned: Bool
  @State private var hovered = false

  var body: some View {
    ZStack(alignment: .top) {
      WindowGrip()
      Capsule().fill(.primary.opacity(hovered ? 0.38 : 0.2))
        .frame(width: hovered ? 44 : 36, height: 4).padding(.top, 5)
        .opacity(pinned || hovered ? 1 : 0).allowsHitTesting(false)
    }
    .frame(height: 12).padding(.horizontal, 56)
    .onHover { hovered = $0 }
    .animation(.smooth(duration: 0.2), value: hovered)
    .animation(.smooth(duration: 0.3), value: pinned)
    .help(pinned ? "Drag to move" : "Drag to keep on screen")
    .accessibilityHidden(true)
  }
}

/// Toggles picture in picture, so the whole panel can stay on screen beside other work.
private struct PinButton: View {
  let store: Store
  @State private var hovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let label = store.pinned ? "Return to the menu bar" : "Keep on screen (picture in picture)"
    Button {
      store.pinned.toggle()
    } label: {
      Image(systemName: store.pinned ? "pip.exit" : "pip.enter")
        .font(.system(size: 13, weight: .medium))
        .contentTransition(
          reduceMotion ? .identity : .symbolEffect(.replace.magic(fallback: .replace.offUp.byLayer))
        )
        .foregroundStyle(store.pinned ? Color.accentColor : hovered ? .primary : .secondary)
        .frame(width: 26, height: 26)
        .background(
          hovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary), in: .circle
        )
        .contentShape(.circle)
    }
    .buttonStyle(Squish(reduceMotion: reduceMotion))
    .onHover { hovered = $0 }
    .animation(.smooth(duration: 0.18), value: hovered)
    .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.25), value: store.pinned)
    .accessibilityLabel(label).help(label)
  }

  /// Presses in quickly and springs back with a little overshoot.
  private struct Squish: ButtonStyle {
    let reduceMotion: Bool
    func makeBody(configuration: Configuration) -> some View {
      configuration.label
        .scaleEffect(configuration.isPressed && !reduceMotion ? 0.86 : 1)
        .animation(
          configuration.isPressed
            ? .easeOut(duration: 0.08) : .spring(duration: 0.4, bounce: 0.45),
          value: configuration.isPressed)
    }
  }
}

/// How far the tab bar has turned into the floating dock, from 0 docked to 1 floating.
///
/// While an edge is dragged it follows the width across a wide band, so the drag scrubs the change
/// back and forth like an interactive transition. Once the panel rests it settles to whichever end
/// the width calls for.
private enum DockMorph {
  static let band = (Theme.dockWidth - 80)...(Theme.dockWidth + 60)
  static func target(width: Double, live: Bool) -> Double {
    guard live else { return width >= Theme.dockWidth ? 1 : 0 }
    let t = min(1, max(0, (width - band.lowerBound) / (band.upperBound - band.lowerBound)))
    return t * t * (3 - 2 * t)
  }
}

/// Moves the morph along a spring one display frame at a time. The spring runs outside SwiftUI's
/// transactions on purpose: an animated transaction begun mid-resize would also catch the resize,
/// and the whole panel would chase the dragged edge instead of tracking it. Only the bar and the
/// mask over the list read the progress, so only they redraw as it moves.
@Observable @MainActor final class DockMotion: NSObject {
  private(set) var progress: Double = 0
  /// Critically damped, and it keeps its velocity when retargeted, so any amount of dragging back
  /// and forth curves smoothly without overshoot or wobble.
  @ObservationIgnored private let spring = Spring(duration: 0.7, bounce: 0)
  @ObservationIgnored private var velocity: Double = 0
  @ObservationIgnored private var target: Double = 0
  @ObservationIgnored private var link: CADisplayLink?
  @ObservationIgnored private var previous: CFTimeInterval = 0
  @ObservationIgnored private var placed = false

  func follow(_ next: Double, animated: Bool) {
    target = next
    guard animated, placed else {
      // The first width, or Reduce Motion: no journey to show.
      placed = true
      stop()
      velocity = 0
      if progress != next { progress = next }
      return
    }
    guard link == nil, abs(target - progress) > 0.0005,
      let screen = NSApp.windows.first(where: { $0 is MenuPanel })?.screen ?? NSScreen.main
    else { return }
    previous = 0
    let link = screen.displayLink(target: self, selector: #selector(step))
    link.add(to: .main, forMode: .common)
    self.link = link
  }
  private func stop() {
    link?.invalidate()
    link = nil
  }
  @objc private func step(_ link: CADisplayLink) {
    // A stalled frame advances by at most two refreshes, so a hitch never becomes a jump.
    let delta =
      previous == 0 ? link.duration : min(link.targetTimestamp - previous, link.duration * 2)
    previous = link.targetTimestamp
    var value = progress
    spring.update(value: &value, velocity: &velocity, target: target, deltaTime: delta)
    if abs(target - value) < 0.0005 && abs(velocity) < 0.002 {
      value = target
      velocity = 0
      stop()
    }
    progress = value
  }
}

/// Keeps the morph following the bar's width and whether an edge is being dragged.
private struct DockFollower: ViewModifier {
  let store: Store
  let dock: DockMotion
  /// The latest width, kept outside the view's state: a live resize changes it every frame and
  /// only the morph it implies should redraw anything.
  @State private var width = Measured()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: Double.self) {
        $0.size.width
      } action: { next in
        width.value = next
        follow()
      }
      .onChange(of: store.resizing) { follow() }
  }
  private func follow() {
    dock.follow(
      DockMorph.target(width: width.value, live: store.resizing), animated: !reduceMotion)
  }
}

/// A measurement a view keeps between updates without redrawing when it changes.
private final class Measured {
  var value: Double = 0
}

/// Applies curves of the morph's progress.
private struct Morphed: ViewModifier {
  var progress: Double
  var opacity: (Double) -> Double = { _ in 1 }
  var scale: (Double) -> Double = { _ in 1 }
  var blur: (Double) -> Double = { _ in 0 }
  func body(content: Content) -> some View {
    content.opacity(opacity(progress)).scaleEffect(scale(progress)).blur(radius: blur(progress))
  }
}

/// Fades the rows out as they reach the docked bar, like a scroll edge under a toolbar, and lets
/// them in under the dock as it lifts. The fade is soft at every stage of the morph, so a dock held
/// mid-change never shows an edge across the list.
private struct DockMask: View {
  let dock: DockMotion
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    // The rows come in only once the dock's glass is there to lie over them, so they never show
    // through the tabs as faint text.
    let t = min(1, max(0, (dock.progress - 0.4) / 0.5))
    let eased = t * t * (3 - 2 * t)
    let floor = Color.black.opacity(eased)
    VStack(spacing: 0) {
      Color.black
      LinearGradient(
        stops: [
          // Gone by the docked bar's top edge, so its hairline never cuts through a row.
          .init(color: .black, location: 0),
          .init(color: floor, location: 1 - PageBar.height / PageBar.floatingHeight),
          .init(color: floor, location: 1),
        ], startPoint: .top, endPoint: .bottom
      )
      .frame(height: PageBar.floatingHeight)
    }
    // Dark glass lets bright icons and bold titles read through it, and its lens folds the rows
    // under its lower rim back up as mirrored text. Fade the rows under the whole dock and down to
    // the panel's edge; light glass already hides them.
    .overlay(alignment: .bottom) {
      if colorScheme == .dark {
        Capsule().fill(.black.opacity(0.7 * eased))
          .frame(width: PageBar.dockSpan + 36, height: PageBar.floatingHeight)
          .blur(radius: 8)
          .blendMode(.destinationOut)
      }
    }
    .compositingGroup()
  }
}

/// Places the tab row and its glass between the docked span and the dock's by the morph's
/// progress. The width is always the panel's own, so a docked bar tracks a dragged edge exactly.
private struct DockLayout: Layout {
  var progress: Double
  private func mix(_ docked: Double, _ floating: Double) -> Double {
    docked + (floating - docked) * progress
  }
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    CGSize(width: proposal.width ?? Theme.width, height: mix(PageBar.height, 68))
  }
  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let width = mix(bounds.width - 20, PageBar.dockSpan)
    let height = mix(46, 44)
    let row = CGRect(
      x: bounds.midX - width / 2, y: bounds.maxY - mix(10, 18) - height, width: width,
      height: height)
    let glass = row.insetBy(dx: -mix(0, 6), dy: -mix(0, 6))
    subviews[0].place(at: glass.origin, proposal: ProposedViewSize(glass.size))
    subviews[1].place(at: row.origin, proposal: ProposedViewSize(row.size))
  }
}

/// The tabs along the bottom. Docked, they span the panel. As the panel widens they gather into a
/// floating glass dock, like an iOS tab bar: the glass condenses around them, the rows beneath
/// come into focus, and each icon swells a little on the way. Drag a tab sideways to reorder the
/// tabs.
private struct PageBar: View {
  let store: Store
  @Namespace private var navigation
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @State private var hovered: Page?
  @State private var pressed: Page?
  @State private var lifted: Page?
  @State private var liftOffset: Double = 0
  @State private var row = Measured()
  @State private var taps: [Page: Int] = [:]
  let dock: DockMotion

  nonisolated static let height: Double = 64
  /// Room under the lists for either bar: the docked bar and the fade above it, or the dock.
  static let floatingHeight: Double = 76
  /// Five tabs at a comfortable width, the dock's own span.
  nonisolated static let dockSpan: Double = 404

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
    taps[page, default: 0] += 1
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
  private func move(_ page: Page, by offset: Int) {
    guard let index = store.pageOrder.firstIndex(of: page) else { return }
    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
      store.movePage(page, to: index + offset)
    }
  }
  /// Follows a press into a sideways drag: the tab lifts and rides the pointer, and its neighbours
  /// slide out of the way as it crosses them.
  private func drag(_ page: Page, _ value: DragGesture.Value) {
    if pressed == nil {
      pressed = page
      press(page)
    }
    if lifted == nil, abs(value.translation.width) > 8 {
      withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { lifted = page }
    }
    guard lifted == page, row.value > 0 else { return }
    let slot = row.value / Double(store.pageOrder.count)
    let target = max(0, min(store.pageOrder.count - 1, Int(value.location.x / slot)))
    if target != store.pageOrder.firstIndex(of: page) {
      withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
        store.movePage(page, to: target)
      }
    }
    let index = Double(store.pageOrder.firstIndex(of: page) ?? 0)
    liftOffset = value.location.x - (index + 0.5) * slot
  }
  private func drop() {
    pressed = nil
    withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.35)) {
      lifted = nil
      liftOffset = 0
    }
  }

  @ViewBuilder private func tab(_ page: Page, at index: Int, reviews count: Int) -> some View {
    let selected = store.page == page
    let label = page == .review && count > 0 ? "Review \(count)" : page.rawValue
    let isLifted = lifted == page
    VStack(spacing: 3) {
      Image(systemName: symbol(page)).font(.system(size: 15, weight: .medium))
        .symbolVariant(selected ? .fill : .none).frame(height: 17)
        // The outline fills in place as the tab is chosen, layer by layer.
        .contentTransition(reduceMotion ? .identity : .symbolEffect(.automatic))
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: selected)
        // A press gives the icon a short downward nod.
        .symbolEffect(
          .bounce.down.byLayer, options: .nonRepeating.speed(1.5), value: taps[page] ?? 0
        )
        // Icons swell a little as they travel between the bar and the dock, and settle at either end.
        .modifier(Morphed(progress: dock.progress, scale: { 1 + 0.07 * sin(.pi * $0) }))
      Text(label).font(.system(size: 11, weight: selected ? .semibold : .medium))
        // Sized to their text, so a resize moves the labels without measuring them again.
        .lineLimit(1).fixedSize()
    }
    .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.74))
    .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.capsule)
    .background {
      Capsule().fill(.fill.quaternary)
        .opacity(hovered == page && !selected && lifted == nil ? 1 : 0)
        .animation(.smooth(duration: 0.16), value: hovered)
    }
    .matchedGeometryEffect(id: page, in: navigation)
    // Scaled before the offset, so the lift doesn't stretch the offset and the tab's centre stays
    // on the pointer.
    .scaleEffect(isLifted ? 1.08 : 1)
    .brightness(isLifted ? 0.06 : 0)
    .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isLifted)
    .offset(x: isLifted ? liftOffset : 0)
    .zIndex(isLifted ? 1 : 0)
    // Outside the offset, so it also covers the slot the row gives the tab. Otherwise a reorder
    // slides the lifted tab toward its new slot while its offset jumps there at once, and the tab
    // whips a whole slot away from the pointer and back. Only its neighbours animate.
    .transaction { if isLifted { $0.animation = nil } }
    .gesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .named("tabs"))
        .onChanged { drag(page, $0) }
        .onEnded { _ in drop() }
    )
    .onHover { inside in
      if inside { hovered = page } else if hovered == page { hovered = nil }
    }
    .contextMenu {
      Button("Move Left") { move(page, by: -1) }.disabled(index == 0)
      Button("Move Right") { move(page, by: 1) }.disabled(index == store.pageOrder.count - 1)
      Divider()
      Button("Reset Tab Order") {
        withAnimation(reduceMotion ? nil : .snappy) { store.pageOrder = Page.allCases }
      }.disabled(store.pageOrder == Page.allCases)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { press(page) }
    .accessibilityAction(named: "Move Left") { move(page, by: -1) }
    .accessibilityAction(named: "Move Right") { move(page, by: 1) }
    .help("\(page.rawValue) · ⌘\(index + 1)")
  }

  var body: some View {
    let count = store.reasons.count
    DockLayout(progress: dock.progress) {
      SwiftUI.Group {
        if reduceTransparency {
          Capsule().fill(.background).overlay { Capsule().strokeBorder(.primary.opacity(0.12)) }
        } else {
          Color.clear.glassEffect(.regular, in: .capsule)
        }
      }
      // The glass gathers in once the tabs have begun to, and is whole before they arrive.
      .modifier(
        Morphed(progress: dock.progress, opacity: { min(1, max(0, ($0 - 0.1) / 0.45)) })
      )
      .allowsHitTesting(false)
      tabs(count)
    }
    // The docked bar's top edge, gone within the first fifth of the morph, softening as it fades
    // rather than lingering as a hard line.
    .background(alignment: .top) {
      VStack { Divider() }.padding(.horizontal, 16)
        .modifier(
          Morphed(
            progress: dock.progress, opacity: { 0.48 * pow(max(0, 1 - $0 * 5), 2) },
            blur: { 3 * min(1, $0 * 5) }))
    }
    .modifier(DockFollower(store: store, dock: dock))
  }

  private func tabs(_ count: Int) -> some View {
    HStack(spacing: 2) {
      ForEach(Array(store.pageOrder.enumerated()), id: \.element) { index, page in
        tab(page, at: index, reviews: count)
      }
    }
    .coordinateSpace(.named("tabs"))
    .onGeometryChange(for: Double.self) {
      $0.size.width
    } action: {
      row.value = $0
    }
    // One capsule follows the selected tab, so nothing crossfades: only its position animates.
    .background {
      let carried = lifted != nil && lifted == store.page
      Capsule().fill(Color.primary.opacity(reduceTransparency ? 0.22 : 0.13))
        .overlay { Capsule().strokeBorder(.primary.opacity(0.06)) }
        .matchedGeometryEffect(id: store.page, in: navigation, isSource: false)
        .transaction { if carried { $0.animation = nil } }
        .scaleEffect(carried ? 1.08 : 1)
        .offset(x: carried ? liftOffset : 0)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2, extraBounce: 0), value: store.page)
    }
  }
}

private struct WorkList: View {
  let store: Store
  /// Room under the list for the floating page bar.
  var bottomInset: Double = 0
  /// Keeps the list to one column, as when the inspector sits beside it.
  var single = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var dragging: String? {
    get { store.draggingSection }
    nonmutating set { store.draggingSection = newValue }
  }

  private enum Block: Identifiable {
    case group(Group)
    case recent
    var id: String {
      switch self {
      case .group(let group): group.id
      case .recent: "Recent"
      }
    }
  }

  var body: some View {
    let reasons = store.page == .review ? store.reasons : [:]
    let groups = store.groups(reasons: reasons)
    let chats = store.conversationGroups
    let showChats = store.showConversationSection
    let recent =
      store.page == .activity && store.metric == nil && store.search.isEmpty && store.filter == nil
      ? store.recent : []
    let blocks = store.arranged(
      groups.map(Block.group) + (recent.isEmpty ? [] : [.recent]), id: \.id)
    let order = blocks.map(\.id).filter(store.canArrange)
    // AppKit rows don't observe the store, so the list reads what they show and hands them
    // fresh state when it changes.
    _ = (
      store.selected, store.armed?.id, store.armed?.signal, store.acting, store.lingering,
      store.marked, store.history.names, store.history.pinned
    )
    var lines: [TableLine] = []
    // Wide, a section's header and rows keep to one column. Ranked by a reading, each header
    // spans the columns and its rows run down each column in turn.
    let ranked = store.metric != nil
    func add(
      _ id: String, _ height: Double? = nil, section: String? = nil, unit: String? = nil,
      flow: TableLine.Flow = .piece, _ content: @escaping () -> some View
    ) {
      // A line whose view is several views stacks them 1 pt apart, as the list does, instead
      // of at a bare host's default spacing.
      lines.append(
        TableLine(
          id: id, height: height, section: section, unit: unit ?? section, flow: flow,
          content: .view { AnyView(VStack(spacing: WorkTable.gap) { content() }) }))
    }
    let summary = store.page == .review && store.search.isEmpty && store.filter == nil
    if store.page == .activity, store.metric == nil || store.metric == .cpu,
      store.search.isEmpty, store.filter == nil, let busy = store.threadPressure
    {
      add("pressure") {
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
            store.resizing
              ? ""
              : "This group has the most threads ready to run. Inspect it without stopping anything."
          )
      }
    }
    if summary { add("summary") { ReviewSummary(store: store) } }
    if showChats { add("threads") { Conversations(store: store, groups: chats) } }
    if groups.isEmpty && recent.isEmpty && !showChats && !summary { add("empty") { empty } }
    for block in blocks {
      switch block {
      case .recent:
        let group = Group(
          id: "Recent", title: "Recent", rows: [], open: !store.collapsed.contains("Recent"))
        add("header:Recent", 28, unit: "Recent") {
          groupHeader(group, count: recent.count, order: order).sectionDrop("Recent", in: self)
        }
        if group.open {
          for server in recent {
            add("recent:\(server.id)", 46, section: "Recent") {
              RecentRow(store: store, server: server).sectionDrop("Recent", in: self)
            }
          }
        }
      case .group(let group):
        add("header:" + group.id, 28, unit: group.id, flow: ranked ? .span : .piece) {
          header(group, order: order)
        }
        if group.open {
          let duplicates = Dictionary(
            grouping: group.rows.filter { $0.ports.isEmpty },
            by: { RowCopy.label(for: $0, store: store) }
          ).filter { $0.value.count > 1 }
          for w in group.rows {
            let pid = duplicates[RowCopy.label(for: w, store: store)] != nil
            lines.append(
              TableLine(
                id: "row:\(w.id)", height: WorkRowView.height, section: group.id, unit: group.id,
                flow: ranked ? .ranked : .piece,
                content: .work(w, reason: reasons[w.id], showPID: pid)))
          }
        }
      }
    }
    return WorkTable(
      store: store, lines: lines, bottomInset: bottomInset, scrollRequest: store.scrollRequest,
      focus: store.inspecting == nil ? store.selected.map { "row:\($0)" } : nil, single: single,
      entered: entered, dropped: dropped
    )
    // A drag that ends outside any section, or outside the panel, still puts the section down.
    .task(id: dragging) {
      while dragging != nil {
        try? await Task.sleep(for: .milliseconds(150))
        if NSEvent.pressedMouseButtons & 1 == 0 { dragging = nil }
      }
    }
    .frame(maxHeight: .infinity)
  }

  private func header(_ group: Group, order: [String]) -> some View {
    HStack(spacing: 0) {
      groupHeader(group, count: group.rows.count, order: order)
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
  }

  /// Moves a section among the page's arrangeable ones, by an offset or to an end.
  private func move(_ id: String, to target: String?) {
    guard let target else { return }
    withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
      store.moveSection(id, to: target)
    }
  }
  fileprivate func entered(_ id: String) {
    guard let dragging, dragging != id, store.canArrange(id) else { return }
    move(dragging, to: id)
  }
  fileprivate var isDragging: Bool { dragging != nil }
  fileprivate func dropped() { dragging = nil }

  private func groupHeader(_ group: Group, count: Int, order: [String]) -> some View {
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
        // Plain colors: a secondary style here would dim the header's own dimmed color again.
        Text("\(count)").monospacedDigit().foregroundStyle(Color.primary.opacity(0.66))
        Spacer()
        if let detail = group.detail {
          Text(detail).foregroundStyle(Color.primary.opacity(0.66))
        }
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
    .help(store.resizing ? "" : group.directory ?? group.title)
    .modifier(
      SectionHandle(
        id: group.id, title: group.title, order: order, arrangeable: store.canArrange(group.id),
        customized: store.sectionOrder[store.page.rawValue] != nil, dragging: dragging,
        begin: { dragging = group.id }, move: move,
        reset: {
          withAnimation(reduceMotion ? nil : .snappy) {
            store.sectionOrder[store.page.rawValue] = nil
          }
        }))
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
    }.padding(.horizontal, 10).frame(height: 46).help(store.resizing ? "" : server.command)
  }
}

/// What a dragged section header carries. Private to Bollard, so a section dropped on a text
/// field or another app is refused instead of pasting its name.
let sectionType = UTType(
  tag: "bollard-section", tagClass: .filenameExtension, conformingTo: .data)!

/// Lets a section header be dragged to reorder its page, with the same moves in its menu for
/// the keyboard and VoiceOver.
private struct SectionHandle: ViewModifier {
  let id: String
  let title: String
  let order: [String]
  let arrangeable: Bool
  let customized: Bool
  let dragging: String?
  let begin: () -> Void
  let move: (String, String?) -> Void
  let reset: () -> Void

  func body(content: Content) -> some View {
    if arrangeable {
      let index = order.firstIndex(of: id) ?? 0
      let previous = index > 0 ? order[index - 1] : nil
      let next = index + 1 < order.count ? order[index + 1] : nil
      content
        .opacity(dragging == id ? 0.4 : 1)
        .onDrag {
          begin()
          let provider = NSItemProvider()
          provider.registerDataRepresentation(
            forTypeIdentifier: sectionType.identifier, visibility: .ownProcess
          ) { done in
            done(Data(id.utf8), nil)
            return nil
          }
          return provider
        } preview: {
          Label(title, systemImage: "line.3.horizontal")
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.regularMaterial, in: .capsule)
        }
        .contextMenu {
          Button("Move Up") { move(id, previous) }.disabled(previous == nil)
          Button("Move Down") { move(id, next) }.disabled(next == nil)
          Button("Move to Top") { move(id, order.first) }.disabled(previous == nil)
          Button("Move to Bottom") { move(id, order.last) }.disabled(next == nil)
          Divider()
          Button("Reset Section Order", action: reset).disabled(!customized)
        }
        .accessibilityAction(named: "Move Up") { move(id, previous) }
        .accessibilityAction(named: "Move Down") { move(id, next) }
    } else {
      content
    }
  }
}

/// A section's header and rows take a dragged section: entering one moves the dragged section
/// into its place, so the list rearranges live under the pointer.
private struct SectionDrop: DropDelegate {
  let id: String
  let list: WorkList
  func validateDrop(info: DropInfo) -> Bool { list.isDragging }
  func dropEntered(info: DropInfo) { list.entered(id) }
  func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
  func performDrop(info: DropInfo) -> Bool {
    list.dropped()
    return true
  }
}

extension View {
  fileprivate func sectionDrop(_ id: String, in list: WorkList) -> some View {
    onDrop(of: [sectionType], delegate: SectionDrop(id: id, list: list))
  }
}
