import AppKit
import BollardCore
import SwiftUI

/// A workload's row in the list, drawn by AppKit.
///
/// Text, the tile and the port capsules are drawn straight into the view's layer, so a row costs
/// a handful of string draws when its data changes and nothing at all while it scrolls. The
/// figures and capsules on the right are a layer of their own, pinned to the right edge, so a
/// resize slides them along instead of redrawing either side. Controls
/// that only some rows show, such as the confirm button and the review checkbox, are made on
/// demand. The context menu is the same SwiftUI menu the inspector uses.
final class WorkRowView: NSView, NSViewToolTipOwner {
  private weak var store: Store?
  private var w: Workload?
  private var reason: String?
  private var showPID = false
  private var hovering = false {
    didSet { if hovering != oldValue { refresh() } }
  }

  // What the row shows, worked out once per update.
  private var heading = ""
  private var subtitle = ""
  private var info = ""
  private var branch: String?
  private var warning = false
  private var pinned = false
  private var selected = false
  private var reviewing = false
  private var ports: [Chip] = []
  private var morePorts = 0
  private var lock: String?
  private var trailing = Trailing.metrics("", "", false)
  private var stoppable = false
  /// Everything layout and drawing read, as of the last redraw. A scan that changes none of it,
  /// the usual case for most rows, costs no layout and no redraw.
  private var drawn: Drawn?
  private struct Drawn: Equatable {
    var heading: String, subtitle: String, info: String
    var branch: String?, lock: String?, button: String?
    var warning: Bool, pinned: Bool, selected: Bool, reviewing: Bool, hovering: Bool
    var showPID: Bool, checkbox: Bool, spinner: Bool
    var pid: Int32
    var tile: String
    var ports: [String]
    var morePorts: Int
    var trailing: Trailing
  }

  private struct Chip {
    let port: Int
    let browser: Bool
    let exposed: Bool
    let help: String
    var rect = NSRect.zero
  }
  private enum Trailing: Equatable {
    case metrics(String, String, Bool)
    case stop
    case control
  }
  private enum Target: Equatable {
    case row
    case port(Int)
    case more, stop
  }

  // Controls made on demand.
  private var checkbox: NSButton?
  private var spinner: NSProgressIndicator?
  private var button: NSButton?
  private var buttonSignal: Signal?

  /// The capsules, lock and figures pinned to the right edge.
  private let trailer = Trailer()
  /// How wide the two lines of text are with nothing cut, as of the last update. While the text
  /// rect stays at least this wide a resize leaves the drawn text as it is.
  private var textNeed: Double?
  /// Whether the trailer's tips are out of date.
  private var tipsStale = true
  /// Counts changes to what the row shows; the picture is rendered again when it moves on.
  private var version = 0
  private var rendered: Picture.Key?
  /// The tile and text, a layer apart from the view's own so a live resize can fade out the end
  /// of text that doesn't fit, rather than cut it afresh at every step.
  private let picture = CALayer()
  private let fade = CALayer()
  /// One fade for each line of text, as the two lines break at different words.
  private let lineFades = [CAGradientLayer(), CAGradientLayer()]
  /// Set while drawing text uncut, for a picture whose end is faded.
  private var uncut = false
  /// Where each word of the uncut text ends, line by line, so a live resize fades a line out
  /// after its last whole word rather than partway through one.
  private var wordEnds: [[Double]] = [[], []]

  // Layout, from the last update.
  private var checkRect = NSRect.zero
  private var tileRect = NSRect.zero
  private var textRect = NSRect.zero
  private var moreRect = NSRect.zero
  private var stopRect = NSRect.zero
  private var trailingRect = NSRect.zero
  private var pressed: Target?

  static let height = 47.0

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    // A resize never redraws by itself: the text keeps its place on the left, the trailer slides
    // with the right edge, and layout() asks for a redraw only when the text must be cut anew.
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    layerContentsPlacement = .left
    layer?.cornerRadius = 11
    let still: [String: CAAction] = [
      "contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull(),
      "colors": NSNull(), "locations": NSNull(),
    ]
    picture.actions = still
    picture.anchorPoint = .zero
    picture.contentsGravity = .left
    fade.actions = still
    fade.anchorPoint = .zero
    for line in lineFades {
      line.actions = still
      line.anchorPoint = .zero
      line.startPoint = CGPoint(x: 0, y: 0.5)
      line.endPoint = CGPoint(x: 1, y: 0.5)
      line.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
      fade.addSublayer(line)
    }
    layer?.insertSublayer(picture, at: 0)
    NotificationCenter.default.addObserver(
      self, selector: #selector(resizeEnded), name: .panelResizeEnded, object: nil)
    // Made once: it follows the visible rect by itself, so nothing is rebuilt as rows move.
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self))
    trailer.row = self
    addSubview(trailer)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }
  // The row's picture is rendered into the layer's contents and kept until what it shows changes,
  // so the redraws AppKit asks for while frames move cost a comparison.
  override var wantsUpdateLayer: Bool { true }

  override func setFrameSize(_ newSize: NSSize) {
    let changed = newSize != frame.size
    super.setFrameSize(newSize)
    if changed { needsLayout = true }
  }

  func show(_ w: Workload, reason: String?, showPID: Bool, store: Store) {
    // A row that slid out from under the pointer, as rows do when the panel glides into place,
    // gets no exit event, so each update checks that the pointer is still over it.
    if self.w?.id != w.id || hovering && !pointerInside { hovering = false }
    self.store = store
    self.w = w
    self.reason = reason
    self.showPID = showPID
    refresh()
  }

  /// Recomputes what the row shows from the workload and the store, then redraws.
  private func refresh() {
    guard let store, let w else { return }
    let copy = RowCopy(w, store: store, reason: reason)
    heading = copy.heading
    subtitle = copy.subtitle
    info = copy.info
    branch =
      w.branch.flatMap { $0 != "main" && $0 != "master" ? $0 : nil }
      .flatMap { reason == nil && w.section != .agents && store.page != .projects ? $0 : nil }
    warning = w.sessionWarning != nil || w.orphan
    pinned = store.pinned(w)
    selected = store.selected == w.id
    reviewing = store.page == .review
    let armed = store.armed.flatMap { $0.id == w.id ? $0.signal : nil }
    ports = []
    morePorts = 0
    lock = nil
    if armed == nil {
      if !w.ports.isEmpty
        && (w.section == .servers || store.metric == .network
          || !w.tcpPorts.isEmpty && w.section != .agents)
      {
        let pages = w.pagePorts
        let ordered = pages + w.ports.filter { !pages.contains($0) }
        for port in ordered.prefix(ordered.count == 2 && !reviewing ? 2 : 1) {
          let url = w.pageURL(port: port)
          let exposed =
            w.section == .servers && w.listeners.contains { $0.wildcard && $0.port == port }
          ports.append(
            Chip(
              port: port, browser: url != nil, exposed: exposed,
              help: (url.map { "Open \($0.absoluteString)" } ?? "Copy port \(port)")
                + (exposed ? " · All interfaces" : "")))
        }
        if w.ports.count > 2 || (reviewing && w.ports.count == 2) { morePorts = w.ports.count - 1 }
      } else if w.blocked != nil && !reviewing {
        lock = w.blocked
      }
    }
    stoppable = store.canControl(w) && !reviewing && w.section != .agents
    var control: (String, Signal, Bool)?
    if store.acting.contains(w.id) {
      trailing = .control
    } else if let armed {
      trailing = .control
      control = (w.actionTitle(armed) + "?", armed, true)
    } else if store.lingering.contains(w.id) && store.canControl(w) {
      trailing = .control
      control = ("Force Quit", .kill, false)
    } else if hovering && stoppable {
      trailing = .stop
    } else if w.members.isEmpty {
      trailing = .metrics("", "", true)
    } else if store.metric == .cpu {
      trailing = .metrics(String(format: "%.1f%%", w.cpu), memoryText(w.memory), false)
    } else {
      trailing = .metrics(
        memoryText(w.memory),
        w.cpu >= 1 ? String(format: "%.0f%% CPU", w.cpu) : uptimeText(w.uptime), false)
    }
    // Controls.
    if store.acting.contains(w.id) {
      if spinner == nil {
        let s = NSProgressIndicator()
        s.style = .spinning
        s.controlSize = .small
        s.isDisplayedWhenStopped = false
        addSubview(s)
        spinner = s
      }
      spinner?.startAnimation(nil)
    } else if let spinner {
      spinner.stopAnimation(nil)
      spinner.removeFromSuperview()
      self.spinner = nil
    }
    if let (title, signal, destructive) = control {
      let b =
        button
        ?? {
          let b = NSButton(title: "", target: self, action: #selector(confirm))
          b.controlSize = .small
          b.bezelStyle = .push
          addSubview(b)
          button = b
          return b
        }()
      b.title = title
      b.hasDestructiveAction = destructive
      b.bezelColor = destructive ? .systemRed : nil
      b.keyEquivalent = ""
      b.sizeToFit()
      buttonSignal = signal
    } else if let button {
      button.removeFromSuperview()
      self.button = nil
      buttonSignal = nil
    }
    if reviewing {
      if store.canMark(w) {
        let c =
          checkbox
          ?? {
            let c = NSButton(checkboxWithTitle: "", target: self, action: #selector(mark))
            c.controlSize = .regular
            addSubview(c)
            checkbox = c
            return c
          }()
        c.state = store.marked.contains(w.id) ? .on : .off
        c.setAccessibilityLabel("Select \(store.name(w))")
      } else {
        checkbox?.removeFromSuperview()
        checkbox = nil
      }
    } else if let checkbox {
      checkbox.removeFromSuperview()
      self.checkbox = nil
    }
    setAccessibilityLabel(
      "\(heading), PID \(String(w.root.pid)), \(info), \(subtitle)"
        + (store.acting.contains(w.id) ? ", working" : ""))
    setAccessibilityHelp("Show details")
    setAccessibilitySelected(selected)
    accessibilityActions()
    let next = Drawn(
      heading: heading, subtitle: subtitle, info: info, branch: branch, lock: lock,
      button: control?.0, warning: warning, pinned: pinned, selected: selected,
      reviewing: reviewing, hovering: hovering, showPID: showPID, checkbox: checkbox != nil,
      spinner: spinner != nil, pid: w.root.pid, tile: TileImages.key(for: w),
      ports: ports.map { "\($0.port) \($0.browser) \($0.exposed) \($0.help)" },
      morePorts: morePorts, trailing: trailing)
    guard next != drawn else { return }
    drawn = next
    textNeed = nil
    tipsStale = true
    version += 1
    trailer.version += 1
    paintBackground()
    needsLayout = true
    needsDisplay = true
    trailer.needsDisplay = true
  }

  /// The hover and selection fill, on the layer itself so it follows a resize without a redraw.
  private func paintBackground() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let fill =
        selected
        ? NSColor.controlAccentColor.withAlphaComponent(0.15)
        : hovering ? NSColor.labelColor.withAlphaComponent(0.065) : nil
      layer?.backgroundColor = fill?.cgColor
    }
  }

  /// The width both lines of text take with nothing cut, as drawText() lays them out.
  private func naturalTextWidth() -> Double {
    let pid = showPID ? width("PID \(String(w?.root.pid ?? 0))", Self.pidFont) + 5 : 0
    let first =
      (pinned ? 14 : 0) + width(heading, Self.headingFont) + 5 + pid
      + (info.isEmpty ? 0 : width(info, Self.infoFont))
    let second =
      (warning ? 17 : 0) + width(subtitle, Self.subtitleFont) + 5
      + (branch.map { width($0, Self.subtitleFont) + 17 } ?? 0)
    return ceil(max(first, second))
  }

  // MARK: Layout

  /// Everything after the name. The system's secondary color is too faint on light glass.
  private static var tone: NSColor { NSColor.labelColor.withAlphaComponent(0.73) }
  private static let headingFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
  private static let infoFont = NSFont.systemFont(ofSize: 12)
  private static let subtitleFont = NSFont.systemFont(ofSize: 11)
  private static let pidFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
  private static let portFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
  private static let moreFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
  private static let metricFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
  private static let metricBold = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

  private func width(_ text: String, _ font: NSFont) -> Double {
    ceil((text as NSString).size(withAttributes: [.font: font]).width)
  }

  override func layout() {
    super.layout()
    let h = bounds.height
    var x = 9.0
    if reviewing {
      // Rows that can't be selected keep the column, with a lock in it, so the names line up.
      checkRect = NSRect(x: x, y: (h - 16) / 2, width: 16, height: 16)
      checkbox?.frame = checkRect
      x += 16 + 8
    }
    tileRect = NSRect(x: x, y: (h - 32) / 2, width: 32, height: 32)
    x = tileRect.maxX + 9
    var right = bounds.width - 9
    // Trailing column, 65 points unless a button needs more.
    trailingRect = .zero
    stopRect = .zero
    if let button {
      let size = button.fittingSize
      let width = max(65, size.width)
      button.frame = NSRect(
        x: right - size.width, y: (h - size.height) / 2, width: size.width, height: size.height)
      trailingRect = NSRect(x: right - width, y: 0, width: width, height: h)
    } else {
      trailingRect = NSRect(x: right - 65, y: 0, width: 65, height: h)
      spinner?.frame = NSRect(x: right - 16, y: (h - 16) / 2, width: 16, height: 16)
      if case .stop = trailing {
        stopRect = NSRect(x: right - 25, y: (h - 25) / 2, width: 25, height: 25)
      }
    }
    right = trailingRect.minX - 8
    // Ports or the lock, right-aligned before the trailing column.
    moreRect = .zero
    if morePorts > 0 {
      let width = max(20, self.width("+\(morePorts)", Self.moreFont))
      moreRect = NSRect(x: right - width, y: (h - 23) / 2, width: width, height: 23)
      right = moreRect.minX - 4
    }
    for i in ports.indices.reversed() {
      let chip = ports[i]
      let width = self.width(":\(chip.port)", Self.portFont) + 14 + (chip.exposed ? 13 : 0)
      ports[i].rect = NSRect(x: right - width, y: (h - 21) / 2, width: width, height: 21)
      right = ports[i].rect.minX - 4
    }
    if !ports.isEmpty || morePorts > 0 {
      right += 4 - 8
    } else if lock != nil {
      right -= 10 + 8
    }
    let previous = textRect
    textRect = NSRect(x: x, y: 0, width: max(0, right - x), height: h)
    let need = textNeed ?? naturalTextWidth()
    textNeed = need
    if textRect.minX != previous.minX
      || textRect.width != previous.width && min(textRect.width, previous.width) < need
    {
      needsDisplay = true
    }
    placeFade()
    // The trailer spans from the leftmost capsule or the lock to the right edge, and only its
    // origin moves while the row's width changes.
    let start = min(
      trailingRect.minX, moreRect.isEmpty ? .infinity : moreRect.minX,
      ports.first.map { $0.rect.minX } ?? .infinity, lock != nil ? lockRect.minX : .infinity)
    let span = NSRect(x: start, y: 0, width: bounds.width - start, height: h)
    if span.size != trailer.frame.size {
      tipsStale = true
      trailer.needsDisplay = true
    }
    trailer.frame = span
    // Every view with tips asks the window server where the pointer is whenever it moves, so a
    // drag on the panel's edge takes them all away until it ends.
    if store?.resizing == true {
      if !trailer.toolTipsRemoved {
        trailer.removeAllToolTips()
        trailer.toolTipsRemoved = true
        tipsStale = true
      }
    } else if tipsStale {
      updateToolTips()
    }
  }

  /// The tips are worked out when shown, so a row that skips a redraw still tells current figures.
  /// They live on the trailer, where they keep their places while a resize slides it along.
  private func updateToolTips() {
    tipsStale = false
    trailer.toolTipsRemoved = false
    trailer.removeAllToolTips()
    let shift = trailer.frame.minX
    func tip(_ rect: NSRect) {
      trailer.addToolTip(rect.offsetBy(dx: -shift, dy: 0), owner: self, userData: nil)
    }
    for chip in ports { tip(chip.rect) }
    if lock != nil { tip(lockRect) }
    switch trailing {
    case .metrics: tip(trailingRect)
    case .stop: tip(stopRect)
    case .control: break
    }
  }

  func view(
    _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
    userData data: UnsafeMutableRawPointer?
  ) -> String {
    let point = convert(point, from: view)
    if let chip = ports.first(where: { $0.rect.contains(point) }) { return chip.help }
    if let lock, lockRect.contains(point) { return lock }
    guard let w else { return "" }
    switch trailing {
    case .metrics where trailingRect.contains(point):
      return String(
        format: "%.1f%% CPU · %@ · up %@", w.cpu, memoryText(w.memory), uptimeText(w.uptime))
    case .stop where stopRect.contains(point):
      return "\(w.actionTitle(.terminate)) · hold ⌥ to force quit"
    default: return ""
    }
  }
  private var lockRect: NSRect {
    NSRect(x: textRect.maxX + 8, y: (bounds.height - 12) / 2, width: 10, height: 12)
  }

  // MARK: Drawing

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    paintBackground()
    needsDisplay = true
    trailer.needsDisplay = true
  }

  override func updateLayer() {
    guard w != nil else {
      picture.contents = nil
      rendered = nil
      return
    }
    // While the text fits, the picture only needs to reach its end, so a resize that leaves it
    // whole renders nothing. Text that doesn't fit is drawn uncut while an edge is dragged and
    // faded where it meets the right side, then cut with an ellipsis once the drag ends.
    let need = textNeed ?? naturalTextWidth()
    let fits = textRect.width >= need
    let live = !fits && store?.resizing == true
    let key = Picture.Key(
      version: version,
      size: CGSize(
        width: ceil(textRect.minX + (fits || live ? need : textRect.width) + 2),
        height: bounds.height),
      detail: fits ? -1 : live ? -2 : textRect.width, appearance: effectiveAppearance.name,
      scale: Double(window?.backingScaleFactor ?? 2), space: window?.colorSpace?.cgColorSpace)
    if key != rendered {
      rendered = key
      uncut = live
      picture.contentsScale = key.scale
      picture.contents = Picture.render(key, appearance: effectiveAppearance) { drawContent() }
      uncut = false
      picture.bounds = CGRect(origin: .zero, size: key.size)
    }
    placeFade()
  }

  /// Masks an uncut picture to the text's room. A line that doesn't fit fades over its last few
  /// points and ends after its last whole word that does, or at the room's edge if none does.
  private func placeFade() {
    guard rendered?.detail == -2 else {
      if picture.mask != nil { picture.mask = nil }
      return
    }
    let room = max(1, textRect.maxX)
    let h = bounds.height
    // The lines meet a point below the first line's 17 pt box.
    let split = (h - 32) / 2 + 18
    fade.frame = CGRect(x: 0, y: 0, width: room, height: h)
    for (i, line) in lineFades.enumerated() {
      let ends = wordEnds[i]
      let whole = (ends.last ?? 0) <= room
      let end = whole ? room : max(1, ends.last(where: { $0 <= room }) ?? room)
      // Each line's band, from the row's top in a flipped layer tree and from its bottom otherwise.
      let band = i == 0 ? 0...split : split...h
      let y = picture.contentsAreFlipped() ? band.lowerBound : h - band.upperBound
      line.frame = CGRect(x: 0, y: y, width: end, height: band.upperBound - band.lowerBound)
      line.locations = whole ? [0, 1, 1] : [0, NSNumber(value: max(0, (end - 18) / end)), 1]
    }
    if picture.mask !== fade { picture.mask = fade }
  }

  @objc private func resizeEnded() {
    if rendered?.detail == -2 { needsDisplay = true }
    if tipsStale { needsLayout = true }
  }

  private func drawContent() {
    guard let w else { return }
    if reviewing, checkbox == nil {
      Symbols.draw(
        "lock.fill", size: 12, weight: .regular, color: .secondaryLabelColor,
        in: checkRect.insetBy(dx: 2, dy: 1))
    }
    TileImages.image(for: w, appearance: effectiveAppearance)?.draw(
      in: tileRect.insetBy(dx: -TileImages.margin, dy: -TileImages.margin))
    drawText()
  }

  /// Draws what sits on the right, in the row's own coordinates.
  fileprivate func drawTrailer() {
    for chip in ports { draw(chip) }
    if morePorts > 0 {
      center(
        "+\(morePorts)", in: moreRect, font: Self.moreFont,
        color: Self.tone)
    }
    if lock != nil {
      Symbols.draw(
        "lock.fill", size: 10, weight: .regular, color: .secondaryLabelColor, in: lockRect)
    }
    switch trailing {
    case .metrics(let first, let second, let locked):
      if locked {
        Symbols.draw(
          "lock.fill", size: 10, weight: .regular, color: .secondaryLabelColor,
          in: NSRect(x: trailingRect.maxX - 10, y: (bounds.height - 12) / 2, width: 10, height: 12))
      } else {
        let top = (bounds.height - 29) / 2
        right(first, at: top, font: Self.metricBold, color: .labelColor)
        right(second, at: top + 16, font: Self.metricFont, color: Self.tone)
      }
    case .stop:
      NSColor.labelColor.withAlphaComponent(0.1).setFill()
      NSBezierPath(ovalIn: stopRect).fill()
      Symbols.draw(
        "stop.fill", size: 10, weight: .regular, color: .labelColor,
        in: stopRect.insetBy(dx: 7, dy: 7))
    case .control: break
    }
  }

  private func drawText() {
    let top = (bounds.height - 32) / 2
    // First line: pin, the name, then the PID and the task, which give way to the name.
    var x = textRect.minX
    let limit = uncut ? .greatestFiniteMagnitude : textRect.maxX
    if uncut { wordEnds = [[], []] }
    if pinned {
      Symbols.draw(
        "pin.fill", size: 9, weight: .regular, color: .secondaryLabelColor,
        in: NSRect(x: x, y: top + 3, width: 9, height: 11))
      x += 9 + 5
    }
    let pid = showPID ? "PID \(String(w?.root.pid ?? 0))" : ""
    let pidWidth = showPID ? width(pid, Self.pidFont) + 5 : 0
    let headingWidth = min(width(heading, Self.headingFont), max(0, limit - x - pidWidth))
    line(
      heading, NSRect(x: x, y: top, width: headingWidth, height: 17), font: Self.headingFont,
      color: .labelColor, mode: .byTruncatingMiddle)
    noteWordEnds(heading, at: x, font: Self.headingFont, line: 0)
    x += headingWidth + 5
    if showPID {
      noteWordEnds(pid, at: x, font: Self.pidFont, line: 0, whole: true)
      line(
        pid, NSRect(x: x, y: top + 3, width: pidWidth - 5, height: 13), font: Self.pidFont,
        color: .secondaryLabelColor, mode: .byClipping)
      x += pidWidth
    }
    if !info.isEmpty, limit - x > 8 {
      line(
        info, NSRect(x: x, y: top + 1, width: limit - x, height: 16), font: Self.infoFont,
        color: .secondaryLabelColor, mode: .byTruncatingTail)
      noteWordEnds(info, at: x, font: Self.infoFont, line: 0)
    }
    // Second line: a warning, what it is, then the branch.
    x = textRect.minX
    let second = top + 19
    let tone = Self.tone
    if warning {
      Symbols.draw(
        "exclamationmark.circle.fill", size: 11, weight: .regular, color: .systemOrange,
        in: NSRect(x: x, y: second, width: 12, height: 13))
      x += 12 + 5
    }
    let branchWidth = branch.map { width($0, Self.subtitleFont) + 17 } ?? 0
    let subtitleWidth = min(width(subtitle, Self.subtitleFont), max(0, limit - x))
    line(
      subtitle, NSRect(x: x, y: second, width: subtitleWidth, height: 14), font: Self.subtitleFont,
      color: tone, mode: .byTruncatingTail)
    noteWordEnds(subtitle, at: x, font: Self.subtitleFont, line: 1)
    x += subtitleWidth + 5
    if let branch, limit - x > 24 {
      Symbols.draw(
        "arrow.triangle.branch", size: 10, weight: .medium, color: tone,
        in: NSRect(x: x, y: second + 1, width: 12, height: 12))
      line(
        branch,
        NSRect(x: x + 17, y: second, width: min(branchWidth - 17, limit - x - 17), height: 14),
        font: Self.subtitleFont, color: tone, mode: .byTruncatingMiddle)
      noteWordEnds(branch, at: x + 17, font: Self.subtitleFont, line: 1, whole: true)
    }
  }

  /// Notes where the words of uncut text drawn at x end; whole text such as a PID or a branch
  /// counts as one word. Measured once a picture is rendered, never during the drag.
  private func noteWordEnds(
    _ text: String, at x: Double, font: NSFont, line: Int, whole: Bool = false
  ) {
    guard uncut else { return }
    let words = whole ? [text[...]] : text.split(separator: " ")
    for word in words {
      wordEnds[line].append(x + width(String(text[..<word.endIndex]), font))
    }
  }

  private func draw(_ chip: Chip) {
    let fill =
      chip.exposed
      ? NSColor.systemOrange.withAlphaComponent(0.24)
      : chip.browser
        ? NSColor.controlAccentColor.withAlphaComponent(0.24)
        : NSColor.labelColor.withAlphaComponent(0.09)
    fill.setFill()
    NSBezierPath(roundedRect: chip.rect, xRadius: 10.5, yRadius: 10.5).fill()
    let color: NSColor = chip.browser || chip.exposed ? .labelColor : Self.tone
    var text = chip.rect.insetBy(dx: 7, dy: 0)
    if chip.exposed {
      Symbols.draw(
        "antenna.radiowaves.left.and.right", size: 10, weight: .regular, color: color,
        in: NSRect(x: text.minX, y: chip.rect.midY - 6, width: 12, height: 12))
      text.origin.x += 13
      text.size.width -= 13
    }
    center(":\(chip.port)", in: text, font: Self.portFont, color: color)
  }

  private func line(
    _ text: String, _ rect: NSRect, font: NSFont, color: NSColor, mode: NSLineBreakMode
  ) {
    guard rect.width > 1 else { return }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = mode
    (text as NSString).draw(
      with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
      attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
  }
  private func center(_ text: String, in rect: NSRect, font: NSFont, color: NSColor) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let size = (text as NSString).size(withAttributes: attributes)
    (text as NSString).draw(
      at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
      withAttributes: attributes)
  }
  private func right(_ text: String, at y: Double, font: NSFont, color: NSColor) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let size = (text as NSString).size(withAttributes: attributes)
    (text as NSString).draw(
      at: NSPoint(x: trailingRect.maxX - size.width, y: y), withAttributes: attributes)
  }

  // MARK: Pointer

  override func mouseEntered(with event: NSEvent) {
    hovering = !(store?.scrolling ?? false)
  }
  override func mouseExited(with event: NSEvent) { hovering = false }
  private var pointerInside: Bool {
    guard let window else { return false }
    return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
      && NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        == window.windowNumber
  }

  private func target(at point: NSPoint) -> Target {
    if let chip = ports.first(where: { $0.rect.contains(point) }) { return .port(chip.port) }
    if moreRect.contains(point) { return .more }
    if stopRect.contains(point) { return .stop }
    return .row
  }
  override func mouseDown(with event: NSEvent) {
    pressed = target(at: convert(event.locationInWindow, from: nil))
  }
  override func mouseUp(with event: NSEvent) {
    defer { pressed = nil }
    let point = convert(event.locationInWindow, from: nil)
    guard let pressed, pressed == target(at: point), bounds.contains(point), let store, let w
    else { return }
    switch pressed {
    case .row: store.select(w)
    case .port(let port):
      if w.pageURL(port: port) != nil {
        store.openSite(w, port: port)
      } else {
        store.copy(String(port))
      }
    case .more:
      let menu = NSHostingMenu(rootView: MorePorts(store: store, w: w))
      menu.popUp(positioning: nil, at: NSPoint(x: moreRect.minX, y: moreRect.maxY), in: self)
    case .stop:
      store.arm(w, NSEvent.modifierFlags.contains(.option) ? .kill : .terminate)
    }
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let store, let w else { return nil }
    return NSHostingMenu(rootView: WorkloadMenu(store: store, w: w))
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  @objc private func confirm() {
    guard let store, let w, let buttonSignal else { return }
    store.arm(w, buttonSignal)
  }
  @objc private func mark() {
    guard let store, let w else { return }
    if checkbox?.state == .on { store.marked.insert(w.id) } else { store.marked.remove(w.id) }
  }

  // MARK: Accessibility

  override func accessibilityPerformPress() -> Bool {
    guard let store, let w else { return false }
    store.select(w)
    return true
  }
  private func accessibilityActions() {
    guard let store, let w else { return }
    var actions = ports.map { chip in
      let browser = w.pageURL(port: chip.port) != nil
      return NSAccessibilityCustomAction(
        name: "\(browser ? "Open" : "Copy") port \(String(chip.port))"
      ) { [weak self] in
        guard let self, let store = self.store, let w = self.w else { return false }
        if browser { store.openSite(w, port: chip.port) } else { store.copy(String(chip.port)) }
        return true
      }
    }
    if stoppable {
      actions.append(
        NSAccessibilityCustomAction(name: "\(w.actionTitle(.terminate)) \(store.name(w))") {
          [weak self] in
          guard let self, let store = self.store, let w = self.w else { return false }
          store.arm(w, .terminate)
          return true
        })
    }
    setAccessibilityCustomActions(actions)
  }
}

/// The ports beyond the first, as the row's "+N" menu lists them.
private struct MorePorts: View {
  let store: Store
  let w: Workload
  var body: some View {
    let pages = w.pagePorts
    let ordered = pages + w.ports.filter { !pages.contains($0) }
    ForEach(ordered.dropFirst(), id: \.self) { port in
      if pages.contains(port) {
        Button("Preview :\(String(port))") { store.openSite(w, port: port, inBrowser: false) }
      }
      Button("Copy :\(String(port))") { store.copy(String(port)) }
    }
    Divider()
    Button("Inspect All Endpoints") { store.select(w) }
  }
}

extension Notification.Name {
  /// Posted when a drag on an edge of the panel ends.
  static let panelResizeEnded = Notification.Name("BollardPanelResizeEnded")
}

/// The right-hand part of a row, drawn by the row in its own coordinates. Clicks and tips pass
/// through to the row.
private final class Trailer: NSView {
  weak var row: WorkRowView?
  var version = 0
  var toolTipsRemoved = false
  private var rendered: Picture.Key?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
  }
  required init?(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func updateLayer() {
    guard let layer else { return }
    let key = Picture.Key(
      version: version, size: bounds.size, detail: 0, appearance: effectiveAppearance.name,
      scale: Double(window?.backingScaleFactor ?? 2), space: window?.colorSpace?.cgColorSpace)
    guard key != rendered else { return }
    rendered = key
    layer.contentsScale = key.scale
    let shift = frame.minX
    layer.contents = Picture.render(key, appearance: effectiveAppearance) {
      let transform = NSAffineTransform()
      transform.translateX(by: -shift, yBy: 0)
      transform.concat()
      row?.drawTrailer()
    }
  }
}

/// Drawing rendered once into a bitmap for a layer's contents.
@MainActor enum Picture {
  /// What a picture was rendered from; the same key means the same picture.
  struct Key: Equatable {
    var version: Int
    var size: CGSize
    /// Any further measure the drawing depends on.
    var detail: Double
    var appearance: NSAppearance.Name
    var scale: Double
    /// The window's colour space: rendered in it, the bitmap goes to the screen unconverted.
    var space: CGColorSpace?
  }

  /// Renders top-down, in points, as a flipped view draws.
  static func render(_ key: Key, appearance: NSAppearance, _ draw: () -> Void) -> CGImage? {
    let width = Int((key.size.width * key.scale).rounded(.up))
    let height = Int((key.size.height * key.scale).rounded(.up))
    guard width > 0, height > 0,
      let space = key.space ?? CGColorSpace(name: CGColorSpace.displayP3),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.translateBy(x: 0, y: Double(height))
    context.scaleBy(x: key.scale, y: -key.scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    appearance.performAsCurrentDrawingAppearance(draw)
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()
  }
}

/// Draws into a bitmap once, so later draws are a plain copy rather than a replay of the drawing.
@MainActor func rasterize(_ size: NSSize, _ draw: (NSRect) -> Void) -> NSImage {
  let scale = NSScreen.main?.backingScaleFactor ?? 2
  let image = NSImage(size: size)
  guard
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded(.up)),
      pixelsHigh: Int((size.height * scale).rounded(.up)), bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
      bitsPerPixel: 0)?.retagging(with: .sRGB)
  else { return image }
  rep.size = size
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  draw(NSRect(origin: .zero, size: size))
  NSGraphicsContext.restoreGraphicsState()
  image.addRepresentation(rep)
  return image
}

/// Tiles drawn once by SwiftUI, then reused as images by every row that shows the same one.
@MainActor enum TileImages {
  /// Room around the tile for its shadow.
  static let margin = 4.0
  private static let cache = NSCache<NSString, NSImage>()

  /// What a workload's tile depends on, apart from light or dark.
  static func key(for w: Workload) -> String {
    let bundle =
      w.section == .apps ? w.root.outerBundle : w.section == .agents ? Tile.agentApp(w) : nil
    return bundle ?? "\(w.kind.icon)|\(Theme.tint(w))"
  }
  static func image(for w: Workload, appearance: NSAppearance) -> NSImage? {
    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let key = key(for: w) + (dark ? "|dark" : "|light")
    if let hit = cache.object(forKey: key as NSString) { return hit }
    let renderer = ImageRenderer(
      content: Tile(w: w).padding(margin).environment(\.colorScheme, dark ? .dark : .light))
    let scale = NSScreen.main?.backingScaleFactor ?? 2
    renderer.scale = scale
    // A bitmap, not the renderer's recorded drawing: replaying that meant converting the app
    // icon's colours afresh on every draw.
    guard let bitmap = renderer.cgImage else { return nil }
    let image = NSImage(
      cgImage: bitmap,
      size: NSSize(width: Double(bitmap.width) / scale, height: Double(bitmap.height) / scale))
    cache.setObject(image, forKey: key as NSString)
    return image
  }
}

/// SF Symbols tinted and sized once, then drawn from cache.
@MainActor enum Symbols {
  private static let cache = NSCache<NSString, NSImage>()

  static func draw(
    _ name: String, size: Double, weight: NSFont.Weight, color: NSColor, in rect: NSRect
  ) {
    // Dynamic colors resolve differently in light and dark, so the appearance is part of the key.
    let appearance = NSAppearance.currentDrawing().name.rawValue
    let key = "\(name)|\(size)|\(weight.rawValue)|\(color)|\(appearance)" as NSString
    let image =
      cache.object(forKey: key)
      ?? {
        // Monochrome, as SwiftUI tints a symbol: cutouts such as the mark in a filled circle
        // stay clear instead of taking the same color.
        let symbol =
          NSImage(systemSymbolName: name, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: size, weight: weight)) ?? NSImage()
        let resolved = color.usingColorSpace(.sRGB) ?? color
        let made = rasterize(symbol.size) { bounds in
          symbol.draw(in: bounds)
          resolved.set()
          bounds.fill(using: .sourceIn)
        }
        cache.setObject(made, forKey: key)
        return made
      }()
    let fitted = image.size
    let origin = NSPoint(
      x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2)
    image.draw(
      in: NSRect(origin: origin, size: fitted), from: .zero, operation: .sourceOver, fraction: 1,
      respectFlipped: true, hints: nil)
  }
}
