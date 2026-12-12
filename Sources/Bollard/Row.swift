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
  /// The desktop app whose icon stands for an agent, when it is installed.
  static func agentApp(_ w: Workload) -> String? { agentApps[w.kind.name] }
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

/// The words a workload's row shows.
@MainActor struct RowCopy {
  let heading: String
  let subtitle: String
  let info: String

  init(_ w: Workload, store: Store, reason: String?) {
    heading = Self.label(for: w, store: store)
    subtitle = Self.subtitle(w, heading, reason, store)
    info = Self.info(w, heading, store)
  }

  static func label(for w: Workload, store: Store) -> String {
    if let alias = store.history.alias(w) { return alias }
    if store.page == .projects || (w.section == .background && w.lead.program.script != nil) {
      return w.jobTitle
    }
    return store.name(w)
  }
  private static func subtitle(_ w: Workload, _ heading: String, _ reason: String?, _ store: Store)
    -> String
  {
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
  private static func info(_ w: Workload, _ heading: String, _ store: Store) -> String {
    if w.section == .agents || w.section == .servers || w.section == .apps
      || store.page == .projects
    {
      return ""
    }
    let task = w.jobTitle
    return task == w.name || task == w.kind.name || task == heading ? "" : task
  }
}

extension Workload {
  func actionTitle(_ signal: Signal) -> String {
    signal == .terminate && section == .apps ? "Quit" : signal.rawValue
  }
}
