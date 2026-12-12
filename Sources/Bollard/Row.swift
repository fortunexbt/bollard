import AppKit
import BollardCore
import SwiftUI

struct Tile: View {
  private static let icons = NSCache<NSString, NSImage>()
  private static let agentApps: [String: String] = {
    let paths = [
      "Claude Code": "/Applications/Claude.app", "Codex": "/Applications/ChatGPT.app",
      "OpenCode": "/Applications/OpenCode.app",
    ]
    return paths.filter { FileManager.default.fileExists(atPath: $0.value) }
  }()
  static func icon(_ bundle: String) -> NSImage {
    if let hit = icons.object(forKey: bundle as NSString) { return hit }
    let image = NSWorkspace.shared.icon(forFile: bundle)
    icons.setObject(image, forKey: bundle as NSString)
    return image
  }
  var w: Workload
  var body: some View {
    if let bundle = w.section == .apps
      ? w.root.outerBundle : w.section == .agents ? Self.agentApps[w.kind.name] : nil
    {
      Image(nsImage: Self.icon(bundle)).resizable().frame(width: 32, height: 32)
        .accessibilityHidden(true)
    } else {
      let tint = Theme.tint(w)
      Image(systemName: w.kind.icon).font(.system(size: 15, weight: .semibold))
        .symbolRenderingMode(.hierarchical).foregroundStyle(.white)
        .frame(width: 30, height: 30)
        .background(tint.gradient, in: .rect(cornerRadius: 8))
        .overlay {
          RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.18), lineWidth: 0.6)
        }
        .shadow(color: tint.opacity(0.16), radius: 2, y: 1)
        .frame(width: 32, height: 32).accessibilityHidden(true)
    }
  }
}

struct Row: View {
  let store: Store
  let w: Workload
  var reason: String?
  var showPID = false
  @State private var hovering = false
  private var selected: Bool { store.selected == w.id }
  private var armed: Signal? { store.armed.flatMap { $0.id == w.id ? $0.signal : nil } }
  private var reviewing: Bool { store.page == .review }
  static func label(for w: Workload, store: Store) -> String {
    if let alias = store.history.alias(w) { return alias }
    if store.page == .projects || (w.section == .background && w.lead.program.script != nil) {
      return w.jobTitle
    }
    return store.name(w)
  }
  private var heading: String { Self.label(for: w, store: store) }

  private var subtitle: String {
    if let reason {
      if w.name != heading && w.section == .background { return "\(w.name) · \(reason)" }
      return reason
    }
    if let warning = w.sessionWarning { return warning }
    if w.section == .apps {
      if w.detail == "Menu bar app" { return w.detail }
      let helpers = w.members.count - 1
      return helpers > 0 ? "\(helpers) helper\(helpers == 1 ? "" : "s")" : "Application"
    }
    if w.isSimulator {
      return w.detail + (w.threads.map { " · " + $0.activeLabel } ?? "")
    }
    if w.section == .system { return "System & tools" }
    if w.section == .agents {
      var parts = [w.sharedHost ? "Shared host" : w.kind.name]
      if !w.sharedHost && w.name != heading && store.page != .projects { parts.append(w.name) }
      if w.detail != w.kind.name { parts.append(w.detail) }
      if let session = w.session {
        if let status = session.status, let updated = session.updated,
          Date().timeIntervalSince(updated) < 120
        {
          parts.append(status)
        }
        if session.name == nil {
          parts.append(String(session.id.uuidString.prefix(6)).lowercased())
        }
      }
      return parts.joined(separator: " · ")
    }
    var parts: [String] = []
    if w.section == .servers && heading != w.jobTitle {
      parts.append(w.jobTitle)
    } else if store.page != .projects && heading != w.name {
      parts.append(w.name)
    } else if w.kind.name != heading {
      parts.append(w.kind.name)
    }
    if !parts.contains(w.origin) { parts.append(w.origin) }
    if w.suspended { parts.append("Suspended") }
    if w.orphan { parts.append("Parent exited") }
    return parts.joined(separator: " · ")
  }
  private var info: String {
    if w.section == .agents || w.section == .servers || w.section == .apps
      || store.page == .projects
    {
      return ""
    }
    let task = w.jobTitle
    return task == w.name || task == w.kind.name || task == heading ? "" : task
  }
  var body: some View {
    HStack(spacing: 8) {
      if reviewing {
        if store.canMark(w) {
          Toggle(
            "Select \(store.name(w))",
            isOn: Binding(
              get: { store.marked.contains(w.id) },
              set: {
                if $0 { store.marked.insert(w.id) } else { store.marked.remove(w.id) }
              })
          ).toggleStyle(.checkbox).labelsHidden().frame(width: 16)
        } else {
          Image(systemName: "lock.fill").frame(width: 16).foregroundStyle(.secondary).help(
            "Inspect only in Review")
        }
      }
      Button {
        store.select(w)
      } label: {
        HStack(spacing: 9) {
          Tile(w: w)
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
              if store.pinned(w) {
                Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.secondary)
              }
              Text(heading).font(.system(size: 13, weight: .semibold)).layoutPriority(1)
                .truncationMode(.middle)
              if showPID {
                Text("PID \(String(w.root.pid))").font(.system(size: 10)).monospacedDigit()
                  .foregroundStyle(.secondary).fixedSize()
              }
              if !info.isEmpty { Text(info).font(.system(size: 12)).foregroundStyle(.secondary) }
            }
            HStack(spacing: 5) {
              if w.sessionWarning != nil || w.orphan {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
              }
              Text(subtitle).layoutPriority(1)
              if let branch = w.branch, branch != "main" && branch != "master", reason == nil,
                w.section != .agents && store.page != .projects
              {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 10, weight: .medium))
                Text(branch).truncationMode(.middle)
              }
            }.font(.system(size: 11)).foregroundStyle(.primary.opacity(0.73))
          }.lineLimit(1)
          Spacer(minLength: 0)
        }.contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(heading), PID \(String(w.root.pid)), \(info), \(subtitle)")
      .accessibilityHint("Show details")
      .accessibilityAddTraits(selected ? .isSelected : [])
      if armed == nil {
        if !w.ports.isEmpty
          && (w.section == .servers || store.metric == .network
            || !w.tcpPorts.isEmpty && w.section != .agents)
        {
          ports
        } else if w.blocked != nil && !reviewing {
          Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(.secondary)
            .help(w.blocked ?? "").accessibilityLabel("Protected")
        }
      }
      trailing
    }
    .padding(.horizontal, 9).frame(height: 47)
    .background(
      selected ? Color.accentColor.opacity(0.15) : hovering ? Color.primary.opacity(0.065) : .clear,
      in: .rect(cornerRadius: 11)
    )
    .contentShape(.rect(cornerRadius: 11))
    .onHover { hovering = $0 && !store.scrolling }
    .contextMenu { WorkloadMenu(store: store, w: w) }
  }
  private var ports: some View {
    let pages = w.pagePorts
    let ordered = pages + w.ports.filter { !pages.contains($0) }
    return HStack(spacing: 4) {
      ForEach(ordered.prefix(ordered.count == 2 && !reviewing ? 2 : 1), id: \.self) { port in
        let url = w.pageURL(port: port)
        let browser = url != nil
        let exposed =
          w.section == .servers && w.listeners.contains { $0.wildcard && $0.port == port }
        Button {
          if browser { store.openSite(w, port: port) } else { store.copy(String(port)) }
        } label: {
          HStack(spacing: 3) {
            if exposed {
              Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 10))
            }
            Text(":\(String(port))").font(.system(size: 11, weight: .medium, design: .monospaced))
          }.padding(.horizontal, 7).frame(height: 21)
            .foregroundStyle(browser || exposed ? Color.primary : Color.secondary)
            .background(
              (exposed ? Color.orange : browser ? Color.accentColor : Color.primary).opacity(
                browser || exposed ? 0.24 : 0.09), in: .capsule)
        }.buttonStyle(.plain)
          .help(
            (url.map { "Open \($0.absoluteString)" } ?? "Copy port \(port)")
              + (exposed ? " · All interfaces" : "")
          )
          .accessibilityLabel("\(browser ? "Open" : "Copy") port \(String(port))")
      }
      if w.ports.count > 2 || (reviewing && w.ports.count == 2) {
        Menu {
          ForEach(ordered.dropFirst(), id: \.self) { port in
            if pages.contains(port) {
              Button("Preview :\(String(port))") { store.openSite(w, port: port, inBrowser: false) }
            }
            Button("Copy :\(String(port))") { store.copy(String(port)) }
          }
          Divider()
          Button("Inspect All Endpoints") { store.select(w) }
        } label: {
          Text("+\(w.ports.count - 1)").font(.system(size: 11, weight: .medium))
            .monospacedDigit().foregroundStyle(.primary.opacity(0.73)).frame(
              minWidth: 20, minHeight: 23)
        }.menuButton("More ports for \(store.name(w))")
      }
    }.fixedSize()
  }
  @ViewBuilder private var trailing: some View {
    if store.acting.contains(w.id) {
      ProgressView().controlSize(.small).frame(width: 65, alignment: .trailing)
    } else if let armed {
      Button(w.actionTitle(armed) + "?") { store.arm(w, armed) }.buttonStyle(.borderedProminent)
        .controlSize(.small).tint(.red).fixedSize()
    } else if store.lingering.contains(w.id) && store.canControl(w) {
      Button("Force Quit") { store.arm(w, .kill) }.controlSize(.small)
    } else if hovering && store.canControl(w) && !reviewing && w.section != .agents {
      Button {
        store.arm(w, NSEvent.modifierFlags.contains(.option) ? .kill : .terminate)
      } label: {
        Image(systemName: "stop.fill").font(.system(size: 10)).frame(width: 25, height: 25)
          .background(.fill.secondary, in: .circle).contentShape(.circle)
      }
      .buttonStyle(.plain).frame(width: 65, alignment: .trailing)
      .help("\(w.actionTitle(.terminate)) · hold ⌥ to force quit")
      .accessibilityLabel("\(w.actionTitle(.terminate)) \(store.name(w))")
    } else {
      Button {
        store.select(w)
      } label: {
        VStack(alignment: .trailing, spacing: 3) {
          if w.members.isEmpty {
            Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(.secondary)
          } else {
            if store.metric == .cpu {
              Text(String(format: "%.1f%%", w.cpu)).fontWeight(.medium)
              Text(memoryText(w.memory)).foregroundStyle(.secondary)
            } else {
              Text(memoryText(w.memory)).fontWeight(.medium)
              Text(w.cpu >= 1 ? String(format: "%.0f%% CPU", w.cpu) : uptimeText(w.uptime))
                .foregroundStyle(.secondary)
            }
          }
        }.font(.system(size: 11)).monospacedDigit().frame(width: 65, alignment: .trailing)
          .contentShape(.rect)
      }.buttonStyle(.plain).accessibilityElement(children: .combine)
        .help(
          String(
            format: "%.1f%% CPU · %@ · up %@", w.cpu, memoryText(w.memory), uptimeText(w.uptime)))
    }
  }
}

extension Workload {
  func actionTitle(_ signal: Signal) -> String {
    signal == .terminate && section == .apps ? "Quit" : signal.rawValue
  }
}
