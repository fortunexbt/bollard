import AppKit
import BollardCore
import ImageIO
import SwiftUI

struct Destination: Identifiable {
  let id: String
  let name: String
  let url: URL
  let note: String
  var owner: Workload?
  var discoveredURL: URL?
  var sharedID: UUID?
  /// The agent that opened this page or left this screenshot.
  var agent: String?
  var agentShot = false
  /// Replaces a file name that means nothing to the user.
  var caption: String?
  var tentative = false
  var browsers: [String] = []
  var image: Bool { url.isFileURL }

  var address: String {
    if let caption { return caption }
    if image { return url.lastPathComponent }
    return String(
      url.absoluteString.dropFirst((url.scheme?.count ?? 0) + 3).prefix { $0 != "?" && $0 != "#" })
  }
}

extension Store {
  var destinations: [Destination] {
    let route = PreviewShelf.localRoute(search)
    let sites = (scan?.sites ?? []).compactMap { site -> Destination? in
      guard let w = workload(site.owner), filter == nil || w.origin == filter else { return nil }
      if let route, route.port != site.port || !w.servesRoute(route) { return nil }
      let requested = route.flatMap { _ in
        PreviewShelf.localRoute(search, scheme: site.url.scheme ?? "http")
      }
      let visit = route == nil ? w.agentVisit(agentVisits, port: site.port) : nil
      var parts = [w.jobTitle]
      if showConversations, let t3 = w.t3 {
        parts.append(t3.source)
        if let title = t3.title { parts.append(title) }
      } else if showConversations, let id = w.threadID,
        let title = thread(id)?.name ?? w.conversations[id]
      {
        parts.append(title)
      } else {
        parts.append(w.origin)
        if let branch = w.branch, branch != "main" && branch != "master" { parts.append(branch) }
      }
      return Destination(
        id: site.id, name: name(w), url: requested ?? visit?.url ?? site.url,
        note: parts.joined(separator: " · "), owner: w, discoveredURL: site.url,
        agent: visit?.agent,
        tentative: site.inferredWeb && site.browsers.isEmpty && visit == nil,
        browsers: site.browsers)
    }
    if route != nil { return sites.count == 1 ? sites : [] }
    let shared = shelf.compactMap { item -> Destination? in
      guard filter == nil else { return nil }
      return Destination(
        id: item.id.uuidString, name: item.title, url: item.url,
        note: item.date.formatted(.relative(presentation: .named)), sharedID: item.id)
    }
    let known = Set(shelf.filter(\.isImage).map(\.url.path))
    let shots = agentShots.compactMap { shot -> Destination? in
      guard filter == nil, !known.contains(shot.url.path) else { return nil }
      let when = shot.date.formatted(.relative(presentation: .named))
      let detail =
        shot.sent
        ? "Sent to you " + when
        : "Latest check " + when + (shot.hidden > 0 ? " · \(shot.hidden) earlier hidden" : "")
      return Destination(
        id: shot.id, name: shot.project.isEmpty ? shot.url.lastPathComponent : shot.project,
        url: shot.url, note: detail, agent: shot.agent, agentShot: true,
        caption: shot.inline ? shot.agent + " screenshot" : nil)
    }
    let words = search.lowercased().split(whereSeparator: \.isWhitespace)
    let ordered =
      shared + sites.filter { !$0.tentative } + shots + sites.filter(\.tentative)
    if words.isEmpty { return ordered }
    return ordered.filter { d in
      var parts = [d.name, d.note, d.address] + d.browsers
      if let w = d.owner { parts += [w.origin, w.branch ?? "", w.lead.cwd, String(w.root.pid)] }
      let text = parts.joined(separator: " ").lowercased()
      return words.allSatisfy { word in
        if let target = SearchTarget(word) {
          switch target {
          case .port(let port): return d.url.port == port
          case .process(let pid): return d.owner?.members.contains { $0.pid == pid } == true
          }
        }
        return text.contains(word)
      }
    }
  }

  func openT3(_ thread: T3Thread) {
    guard showConversations, let url = thread.link,
      let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code")
    else {
      notice = "T3 Code is unavailable."
      return
    }
    Task {
      do {
        try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
        (NSApp.delegate as? AppDelegate)?.close(reason: "conversation")
      } catch { notice = "T3 Code couldn’t open this conversation." }
    }
  }

  func openSite(_ w: Workload, port: Int? = nil, inBrowser: Bool = true) {
    let url = port.map { w.pageURL(port: $0) } ?? w.url
    guard let url else { return }
    visit(
      Destination(id: "direct", name: name(w), url: url, note: "", owner: w), inBrowser: inBrowser)
  }

  func visit(
    _ d: Destination, safari: Bool = false, technologyPreview: Bool = false, inBrowser: Bool = false
  ) {
    Task {
      do {
        let url: URL
        let server: PreviewServer?
        if let id = d.sharedID {
          (url, server) = try await Task.detached(priority: .userInitiated) {
            try PreviewShelf.resolve(id)
          }.value
        } else if d.agentShot {
          let path = d.url.path
          guard
            let checked = await Task.detached(
              priority: .userInitiated,
              operation: {
                PreviewShelf.image(at: path)
              }
            ).value
          else { throw SafetyError("This screenshot was moved or deleted.") }
          url = checked
          server = nil
        } else {
          guard let w = d.owner, let port = d.url.port,
            let current = workload(w.id), current.pageURL(port: port) == (d.discoveredURL ?? d.url),
            current.servesRoute(d.url),
            let endpoint = PreviewServer(w, port: port)
          else {
            notice = "This server changed. Refreshing previews."
            refresh()
            return
          }
          url = d.url
          server = endpoint
        }
        if url.isFileURL {
          try await openPreview(url)
        } else {
          guard let server,
            await Task.detached(
              priority: .userInitiated,
              operation: {
                server.serving()
              }
            ).value
          else {
            notice = "This server changed. Refreshing previews."
            refresh()
            return
          }
          if inBrowser {
            guard NSWorkspace.shared.open(url) else {
              throw SafetyError("Could not open this site.")
            }
          } else if safari {
            try await openSafari(url, technologyPreview: technologyPreview)
          } else {
            SiteWindow.show(url, name: d.name, server: server)
          }
        }
        (NSApp.delegate as? AppDelegate)?.close(reason: "preview")
      } catch { notice = error.localizedDescription }
    }
  }

  func movePreview(_ delta: Int) {
    let sites = destinations
    let items =
      sites.filter { !$0.tentative }.map(\.id) + captureGroups.map(\.id)
      + previewDevices.compactMap { $0.simulator?.previewKey } + sites.filter(\.tentative).map(\.id)
    guard !items.isEmpty else { return }
    let index = items.firstIndex { $0 == previewSelection } ?? (delta > 0 ? -1 : items.count)
    previewSelection = items[min(items.count - 1, max(0, index + delta))]
  }
  func openSelectedPreview(safari: Bool = false) {
    let items = destinations
    if let id = previewSelection {
      if let device = previewDevices.compactMap(\.simulator).first(where: { $0.previewKey == id }) {
        if safari {
          notice = "Press Return to preview this simulator."
        } else {
          openSimulator(device)
        }
        return
      }
      if let group = captureGroups.first(where: { $0.id == id }) {
        if safari { notice = "Press Return to open this screenshot gallery." } else { visit(group) }
        return
      }
      if let item = items.first(where: { $0.id == id }) {
        if safari && item.image {
          notice = "Press Return to open this screenshot in Preview."
        } else {
          visit(item, safari: safari)
        }
        return
      }
      previewSelection = nil
      notice = "That preview changed. Select it again."
    } else if safari {
      if let item = items.first(where: { !$0.image }) {
        visit(item, safari: true)
      } else {
        notice = "No local site matches this search."
      }
    } else if let item = items.first, !item.tentative {
      visit(item)
    } else if let group = captureGroups.first {
      visit(group)
    } else if let device = previewDevices.first?.simulator {
      openSimulator(device)
    } else if let item = items.first {
      visit(item)
    }
  }
  func forgetPreview(_ id: UUID) {
    Task {
      do {
        try await Task.detached { try PreviewShelf.remove(id) }.value
        shelf.removeAll { $0.id == id }
      } catch { notice = error.localizedDescription }
    }
  }
}

struct Previews: View {
  let store: Store
  /// Room under the list for the floating page bar.
  var bottomInset: Double = 0
  /// Keeps the list to one column, as when the inspector sits beside it.
  var single = false
  private static let gap = 2.0

  var body: some View {
    let items = store.destinations
    let live = items.filter { $0.sharedID == nil && !$0.tentative && !$0.agentShot }
    let shots = items.filter(\.agentShot)
    let other = items.filter(\.tentative)
    let shared = items.filter { $0.sharedID != nil }
    let captures = store.captureGroups
    let devices = store.previewDevices
    let current = store.previewSelection.flatMap { id in items.first { $0.id == id } }
    let photo = current?.image ?? (store.previewSelection == nil && items.first?.image == true)
    let noSite = live.isEmpty && shared.isEmpty && shots.isEmpty
    let gallery =
      store.previewSelection?.hasPrefix("project-shots:") ?? (noSite && !captures.isEmpty)
    let simulator =
      store.previewSelection?.hasPrefix("device:")
      ?? (noSite && captures.isEmpty && !devices.isEmpty)
    var lines: [TableLine] = []
    func add(
      _ id: String, _ height: Double?, unit: String? = nil, flow: TableLine.Flow = .piece,
      _ content: @escaping () -> some View
    ) {
      lines.append(
        TableLine(
          id: id, height: height, unit: unit, flow: flow,
          content: .view { AnyView(VStack(spacing: Self.gap) { content() }) }))
    }
    // Wide, a heading and its rows keep to one column, and the screenshots span them all.
    func section(_ title: String, items: [Destination]) {
      add("section:" + title, 27, unit: title) {
        Text("\(title)  \(items.count)").font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.secondary)
          .padding(.leading, 9).frame(
            maxWidth: .infinity, maxHeight: .infinity, alignment: .leading
          )
          .help(
            items.first?.tentative == true
              ? "These listeners may speak HTTP. Bollard hasn’t contacted them." : title)
      }
      for item in items {
        add(item.id, 68, unit: title) { PreviewRow(store: store, item: item) }
      }
    }
    if !shared.isEmpty { section("Saved & shared", items: shared) }
    if !live.isEmpty { section("Local sites", items: live) }
    if !shots.isEmpty { section("From agents", items: shots) }
    if !captures.isEmpty {
      add("capture-strip", nil, flow: .span) { CaptureStrip(store: store, groups: captures) }
    }
    if !devices.isEmpty {
      add("section:Simulators", 27, unit: "Simulators") {
        Text("Simulators  \(devices.count)").font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.secondary)
          .padding(.leading, 9).frame(
            maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      }
      for row in devices {
        if let device = row.simulator {
          add(device.previewKey, 50, unit: "Simulators") {
            DeviceRow(store: store, row: row, device: device)
          }
        }
      }
    }
    if !other.isEmpty { section("Possible sites", items: other) }
    if items.isEmpty && captures.isEmpty && devices.isEmpty {
      add("empty", nil) { empty }
    }
    return VStack(spacing: 0) {
      WorkTable(
        store: store, lines: lines, bottomInset: bottomInset + 2,
        scrollRequest: store.scrollRequest,
        focus: store.previewSelection.map { $0.hasPrefix("project-shots:") ? "capture-strip" : $0 },
        single: single, gap: Self.gap, inset: 10)
      HStack {
        if !items.isEmpty || !captures.isEmpty || !devices.isEmpty {
          Text(
            gallery
              ? "↩ Open gallery"
              : simulator
                ? "↩ Preview simulator" : photo ? "↩ Open in Preview" : "↩ WebKit   ·   ⌘O Safari"
          ).foregroundStyle(.secondary)
        }
        Spacer()
      }.font(.system(size: 11)).padding(.horizontal, 18).padding(.vertical, 9)
    }
  }

  private var empty: some View {
    VStack(spacing: 8) {
      Image(systemName: "macwindow").font(.system(size: 32, weight: .light))
        .foregroundStyle(.secondary)
      if store.search.isEmpty && store.filter == nil {
        Text("No previews yet").font(.system(size: 14, weight: .semibold))
        Text(
          "Local web servers appear here, with the pages and screenshots your agents leave for you."
        )
        .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        .frame(maxWidth: 270)
      } else if PreviewShelf.localRoute(store.search) != nil {
        Text("No matching local server").fontWeight(.medium)
        Text("Start the project, check the address or clear the source filter.")
          .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(
            .center
          )
          .frame(maxWidth: 250)
        Button("Refresh Previews") { store.refreshNow() }.buttonStyle(.link)
      } else if store.search.contains("://")
        || store.search.lowercased().hasPrefix("localhost:")
      {
        Text("Check the local address").fontWeight(.medium)
        Text(
          "Include a loopback host and port. Leave out passwords, tokens and sign-in codes."
        )
        .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        .frame(maxWidth: 260)
      } else {
        Text("No matching previews").fontWeight(.medium)
        Button("Clear Search and Filters") {
          store.search = ""
          store.filter = nil
        }.buttonStyle(.link)
      }
    }.frame(maxWidth: .infinity).padding(.top, 55)
  }
}

private struct PreviewRow: View {
  let store: Store
  let item: Destination
  @State private var hovering = false
  @State private var thumbnail: CGImage?

  var body: some View {
    HStack(spacing: 10) {
      Button {
        store.visit(item)
      } label: {
        HStack(spacing: 11) {
          if let thumbnail {
            Image(decorative: thumbnail, scale: 2).resizable().scaledToFill()
              .frame(width: 64, height: 45, alignment: .top).clipShape(.rect(cornerRadius: 7))
          } else if let w = item.owner {
            Tile(w: w)
          } else {
            Image(systemName: item.image ? "photo" : "link").font(
              .system(size: 17, weight: .semibold)
            )
            .foregroundStyle(.tint).frame(width: 32, height: 32)
          }
          VStack(alignment: .leading, spacing: 3) {
            Text(item.name).font(.system(size: 13, weight: .semibold))
            HStack(spacing: 5) {
              Text(item.address).font(.system(size: 12, weight: .medium, design: .monospaced))
                .layoutPriority(1)
              if let agent = item.agent, !item.image {
                Image(systemName: "sparkles").font(.system(size: 11, weight: .medium))
                  .foregroundStyle(.secondary).help("Opened by \(agent)")
                  .accessibilityLabel("Opened by \(agent)")
              } else if let browser = item.browsers.first {
                Text(
                  "Seen in " + browser
                    + (item.browsers.count > 1 ? " +\(item.browsers.count - 1)" : "")
                )
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .help(
                  "Connected in the last two minutes · " + item.browsers.joined(separator: ", "))
              }
            }
            Text(item.note).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.7))
              .truncationMode(.tail)
          }.lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
        }.contentShape(.rect)
      }.buttonStyle(.plain).help(
        item.note + "\n" + (item.image ? "Open in Preview" : "Open in a private WebKit window"))
      if store.showConversations, let w = item.owner {
        if let t3 = w.t3, t3.link != nil {
          Button("Open Conversation in T3 Code", systemImage: "arrow.up.forward.circle") {
            store.openT3(t3)
          }.buttonStyle(.borderless).labelStyle(.iconOnly).help("Open Conversation in T3 Code")
        } else if let id = w.threadID, let thread = store.thread(id) {
          Button("Open Conversation in Codex", systemImage: "arrow.up.forward.circle") {
            store.openChat(thread)
          }.buttonStyle(.borderless).labelStyle(.iconOnly).help("Open Conversation in Codex")
        }
      }
      if !item.image {
        Button("Safari", systemImage: "safari") { store.visit(item, safari: true) }
          .controlSize(.small).fixedSize().help("Open in Safari")
      }
      Menu {
        if let w = item.owner {
          Button("Inspect \(store.name(w))") { store.select(w) }
          if store.showConversations, let t3 = w.t3, t3.link != nil {
            Button("Open Conversation in T3 Code") { store.openT3(t3) }
          }
          if store.showConversations, let id = w.threadID, let thread = store.thread(id) {
            Button("Open Conversation in Codex") { store.openChat(thread) }
          }
          if !w.lead.cwd.isEmpty && w.lead.cwd != "/" {
            Button("Show Project in Finder") {
              NSWorkspace.shared.open(URL(fileURLWithPath: w.lead.cwd))
            }
          }
        }
        if !item.image {
          Button("Open in WebKit") { store.visit(item) }
          Button("Open in Safari") { store.visit(item, safari: true) }
          if NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.SafariTechnologyPreview") != nil
          {
            Button("Open in Safari Technology Preview") {
              store.visit(item, safari: true, technologyPreview: true)
            }
          }
        }
        Button(item.image ? "Copy Path" : "Copy URL") {
          store.copy(item.image ? item.url.path : item.url.absoluteString)
        }
        if let id = item.sharedID { Button("Remove from Previews") { store.forgetPreview(id) } }
      } label: {
        Image(systemName: "ellipsis").frame(width: 20, height: 26)
      }.menuButton("Preview actions")
    }
    .padding(.horizontal, 9).frame(height: 68)
    .background(
      store.previewSelection == item.id
        ? Color.accentColor.opacity(0.15) : hovering ? Color.primary.opacity(0.065) : .clear,
      in: .rect(cornerRadius: 12)
    )
    .onHover { hovering = $0 && !store.scrolling }
    .task(id: item.id) {
      guard item.image else { return }
      let shot =
        if let id = item.sharedID {
          try? await ScreenshotReader.shared.read(id, pixels: 360)
        } else {
          try? await ScreenshotReader.shared.read(file: item.url, pixels: 360)
        }
      if !Task.isCancelled { thumbnail = shot }
    }
  }
}
