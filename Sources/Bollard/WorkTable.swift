import AppKit
import BollardCore
import SwiftUI

/// One line of a native list: a stable identity, a height, and what it shows.
struct TableLine {
  enum Content {
    /// A workload's row, drawn by AppKit.
    case work(Workload, reason: String?, showPID: Bool)
    /// Anything else, drawn by SwiftUI.
    case view(() -> AnyView)
  }
  /// How a line takes part when a wide list flows into columns.
  enum Flow {
    /// Stays in one column, together with the neighbouring lines of its unit.
    case piece
    /// Spans every column.
    case span
    /// One of a ranking: consecutive ranked lines run down each column in turn.
    case ranked
    /// Repeated over each column, like the header of a ranking.
    case echo
  }
  let id: String
  /// Points, without the gap between lines. Nil measures the content at its column's width.
  let height: Double?
  /// The section a dragged section header moves to when it passes over this line.
  var section: String?
  /// Neighbouring pieces with the same unit share a column and move between columns as one,
  /// like a section's header and its rows.
  var unit: String?
  var flow = Flow.piece
  /// Lines measured alike share this key, so a long list measures one of them, not each.
  var sizing: String?
  let content: Content
}

/// Where the lines of a list go: down one column, or flowed into up to three when there's room.
enum ListFlow {
  /// The narrowest a column gets, and the gutter between columns.
  static let column = 360.0
  static let gutter = 12.0
  /// How far past a threshold the room must go before the count changes, so a hand resting on
  /// the edge doesn't flicker between layouts.
  static let slack = 16.0

  struct Placed {
    /// The line's identity, or for a line repeated over each column, its copy's.
    let key: String
    let line: Int
    let frame: CGRect
    /// The column the line sits in, -1 for one spanning them all.
    let column: Int
    /// Lines with the same unit move between columns together.
    let unit: Int
  }

  /// The column count for `room`, coming from `current`.
  static func columns(room: Double, current: Int?) -> Int {
    var count = 1
    for next in 2...3 {
      let threshold = Double(next) * (column + gutter) - gutter
      let held = current.map { next > $0 ? slack : -slack } ?? 0
      if room >= threshold + held { count = next }
    }
    return count
  }

  /// Splits units, in order, into `count` contiguous runs whose tallest is as short as it can be.
  /// A tie keeps units in the leading columns.
  static func split(_ heights: [Double], into count: Int) -> [Range<Int>] {
    let n = heights.count
    guard count > 1 else { return [0..<n] }
    var sums = [0.0]
    for h in heights { sums.append(sums.last! + h) }
    var best: (most: Double, cuts: [Int])?
    for i in stride(from: n, through: 0, by: -1) {
      for j in stride(from: n, through: count == 3 ? i : n, by: -1) {
        let cuts = count == 3 ? [0, i, j, n] : [0, i, n]
        let most = (1..<cuts.count).map { sums[cuts[$0]] - sums[cuts[$0 - 1]] }.max() ?? 0
        if best == nil || most < best!.most - 0.5 { best = (most, cuts) }
      }
    }
    let cuts = best!.cuts
    return (1..<cuts.count).map { cuts[$0 - 1]..<cuts[$0] }
  }

  /// Places every line in `columns` columns across `width`, and returns how tall they stand.
  /// Runs of pieces are split into columns as evenly as their order allows. A span, a ranking or
  /// a repeated line ends a run, and the next run starts below the tallest column.
  static func place(
    _ lines: [TableLine], columns: Int, width: Double, inset: Double, gap: Double,
    height: (Int, Double) -> Double
  ) -> (placed: [Placed], height: Double) {
    let room = max(0, width - 2 * inset)
    let wide = room > 0 ? (room - gutter * Double(columns - 1)) / Double(columns) : 0
    func x(_ column: Int) -> Double { inset + Double(column) * (wide + gutter) }
    var placed: [Placed] = []
    placed.reserveCapacity(lines.count)
    var y = 0.0
    var units = 0
    var run: [(unit: Int, lines: [(Int, Double)], total: Double)] = []
    func settle() {
      guard !run.isEmpty else { return }
      var bottom = y
      for (column, range) in split(run.map(\.total), into: columns).enumerated() {
        var top = y
        for unit in run[range] {
          for (line, h) in unit.lines {
            placed.append(
              Placed(
                key: lines[line].id, line: line,
                frame: CGRect(x: x(column), y: top, width: wide, height: h),
                column: column, unit: unit.unit))
            top += h + gap
          }
        }
        bottom = max(bottom, top)
      }
      y = bottom
      run = []
    }
    var i = 0
    while i < lines.count {
      let line = lines[i]
      switch line.flow {
      case .piece:
        let h = height(i, wide)
        if let unit = line.unit, i > 0, lines[i - 1].unit == unit, case .piece = lines[i - 1].flow,
          !run.isEmpty
        {
          run[run.count - 1].lines.append((i, h))
          run[run.count - 1].total += h + gap
        } else {
          run.append((units, [(i, h)], h + gap))
          units += 1
        }
        i += 1
      case .span:
        settle()
        let h = height(i, room)
        placed.append(
          Placed(
            key: line.id, line: i, frame: CGRect(x: inset, y: y, width: room, height: h),
            column: columns > 1 ? -1 : 0, unit: units))
        units += 1
        y += h + gap
        i += 1
      case .echo:
        settle()
        let h = height(i, wide)
        for column in 0..<columns {
          placed.append(
            Placed(
              key: column == 0 ? line.id : "\(line.id)#\(column)", line: i,
              frame: CGRect(x: x(column), y: y, width: wide, height: h), column: column,
              unit: units))
          units += 1
        }
        y += h + gap
        i += 1
      case .ranked:
        settle()
        var end = i
        while end < lines.count, case .ranked = lines[end].flow { end += 1 }
        let per = Int((Double(end - i) / Double(columns)).rounded(.up))
        var tops = Array(repeating: y, count: columns)
        for (k, line) in (i..<end).enumerated() {
          let column = min(columns - 1, k / max(1, per))
          let h = height(line, wide)
          placed.append(
            Placed(
              key: lines[line].id, line: line,
              frame: CGRect(x: x(column), y: tops[column], width: wide, height: h),
              column: column, unit: units))
          units += 1
          tops[column] += h + gap
        }
        y = tops.max() ?? y
        i = end
      }
    }
    settle()
    return (placed, max(0, y - gap))
  }
}

/// A list drawn by AppKit instead of a SwiftUI stack, flowed into columns when it's wide.
///
/// The list scrolls by moving already-drawn layers, keeps only the lines near the view alive and
/// recycles cells as lines scroll in. So a fling costs no SwiftUI layout at all, and showing a
/// page builds the dozen lines on screen rather than every line on the page.
///
/// When the column count changes, nothing crosses anything. A line that keeps its column springs
/// from where it is drawn to its new place and width, all on one curve, so neighbours keep their
/// gap the whole way. A line that changes column never travels: it fades out where it is, then
/// grows into its new place once no line still on its way will pass over it.
struct WorkTable: NSViewRepresentable {
  let store: Store
  let lines: [TableLine]
  /// Room under the last line, for the floating page bar.
  let bottomInset: Double
  /// Changes ask the list to return to the top.
  let scrollRequest: Int
  /// The line to keep in view.
  let focus: String?
  /// Keeps the list to one column, as when the inspector sits beside it.
  var single = false
  var gap = 1.0
  /// Between the list's sides and its lines.
  var inset = 9.0
  /// A dragged section header passed over a line of this section.
  var entered: (String) -> Void = { _ in }
  /// A dragged section header was let go.
  var dropped: () -> Void = {}

  static let gap = 1.0

  func makeCoordinator() -> Coordinator { Coordinator(store: store) }

  func makeNSView(context: Context) -> NSScrollView {
    let canvas = Canvas()
    canvas.coordinator = context.coordinator
    canvas.registerForDraggedTypes([NSPasteboard.PasteboardType(sectionType.identifier)])
    canvas.setAccessibilityRole(.list)
    let scroll = Scroll()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.horizontalScrollElasticity = .none
    scroll.automaticallyAdjustsContentInsets = false
    scroll.documentView = canvas
    scroll.coordinator = context.coordinator
    context.coordinator.attach(scroll, canvas)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let coordinator = context.coordinator
    let insets = NSEdgeInsets(top: 1, left: 0, bottom: 8 + bottomInset, right: 0)
    if scroll.contentInsets.bottom != insets.bottom {
      scroll.contentInsets = insets
      scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
    }
    coordinator.entered = entered
    coordinator.dropped = dropped
    coordinator.show(lines, single: single, gap: gap, inset: inset)
    if coordinator.scrollRequest != scrollRequest {
      coordinator.scrollRequest = scrollRequest
      scroll.contentView.scroll(to: NSPoint(x: 0, y: -insets.top))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    if coordinator.focus != focus {
      coordinator.focus = focus
      if let focus { coordinator.reveal(focus) }
    }
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    coordinator.detach()
  }

  /// Lays the list out again whenever the scroll view's width changes, in the same pass.
  final class Scroll: NSScrollView {
    weak var coordinator: Coordinator?
    override func tile() {
      super.tile()
      coordinator?.fit()
    }
  }

  /// The scrolled content. Keeps the store's arrow keys and typing in the search field: the list
  /// never takes focus.
  final class Canvas: NSView {
    weak var coordinator: Coordinator?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    // Responsive scrolling asks for content ahead of the view; that's when lines are made.
    override func prepareContent(in rect: NSRect) {
      super.prepareContent(in: rect)
      coordinator?.tile()
    }
    // Section headers are dragged to reorder a page. A row takes the drag for its section, so the
    // page rearranges live under the pointer.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard let coordinator else { return [] }
      if let section = coordinator.section(at: convert(sender.draggingLocation, from: nil)) {
        coordinator.entered(section)
      }
      return .move
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      coordinator?.dropped()
      return true
    }
    override func draggingEnded(_ sender: NSDraggingInfo) { coordinator?.dropped() }
  }

  /// What a line looks like on screen this frame.
  struct Shown {
    static let whole = CGSize(width: 1, height: 1)
    var frame: CGRect
    var alpha = 1.0
    var scale = whole
    var blur = 0.0
    /// The lens over the content: above 0 it swells the middle, below 0 it pinches it.
    var bend = 0.0
  }

  /// A line's cell: its AppKit row or SwiftUI host, which it can fade, blur and scale.
  final class Cell: NSView {
    let content: NSView
    private var shown = Shown(frame: .zero)
    init(_ content: NSView) {
      self.content = content
      super.init(frame: .zero)
      wantsLayer = true
      content.translatesAutoresizingMaskIntoConstraints = true
      content.autoresizingMask = [.width, .height]
      addSubview(content)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func apply(_ next: Shown) {
      if frame != next.frame { frame = next.frame }
      if next.alpha != shown.alpha { alphaValue = next.alpha }
      let resized = next.frame.size != shown.frame.size
      if next.scale != shown.scale || (next.scale != Shown.whole && resized) {
        // About the centre, so a line forming never reaches past its place.
        let w = next.frame.width / 2
        let h = next.frame.height / 2
        layer?.sublayerTransform =
          next.scale == Shown.whole
          ? CATransform3DIdentity
          : CATransform3DConcat(
            CATransform3DConcat(
              CATransform3DMakeTranslation(-w, -h, 0),
              CATransform3DMakeScale(next.scale.width, next.scale.height, 1)),
            CATransform3DMakeTranslation(w, h, 0))
      }
      if next.blur != shown.blur || next.bend != shown.bend || (next.bend != 0 && resized) {
        var filters: [CIFilter] = []
        if next.bend != 0, let bump = CIFilter(name: "CIBumpDistortion") {
          let size = next.frame.size
          bump.setValue(CIVector(x: size.width / 2, y: size.height / 2), forKey: kCIInputCenterKey)
          bump.setValue(max(size.width, size.height) * 0.55, forKey: kCIInputRadiusKey)
          bump.setValue(next.bend, forKey: kCIInputScaleKey)
          filters.append(bump)
        }
        if next.blur > 0.05, let blur = CIFilter(name: "CIGaussianBlur") {
          blur.setValue(next.blur, forKey: kCIInputRadiusKey)
          filters.append(blur)
        }
        if !filters.isEmpty { content.layerUsesCoreImageFilters = true }
        if !filters.isEmpty || !content.contentFilters.isEmpty { content.contentFilters = filters }
      }
      shown = next
    }
  }

  /// A change of column count in flight.
  private enum Motion {
    /// Keeps its column: drawn `shift` from its place, and `width` wide, until the spring closes
    /// both.
    case stay(shift: CGVector, width: Double)
    /// Changes column: fades out `shift` from its place at its old size, then grows in at its
    /// place at `arrival`.
    case move(shift: CGVector, size: CGSize, faded: Double, arrival: Double)
  }

  /// A line no longer placed, such as a column's copy of a header, fading where it stood.
  private struct Ghost {
    let cell: Cell
    let frame: CGRect
    let faded: Double
  }

  @MainActor final class Coordinator: NSObject {
    let store: Store
    private weak var scroll: NSScrollView?
    private weak var canvas: Canvas?
    private var lines: [TableLine] = []
    private var single = false
    private var gap = 1.0
    private var inset = 9.0
    private var placed: [ListFlow.Placed] = []
    /// Index into `placed` for each key.
    private var slot: [String: Int] = [:]
    /// The width and column count the lines are placed for.
    private var width = 0.0
    private var columns: Int?
    /// Measured heights of free-form lines, by sizing key and width.
    private var measured: [String: (width: Double, height: Double)] = [:]
    private let sizer = NSHostingController(rootView: AnyView(EmptyView()))
    /// Cells on the canvas, by key; spare workload rows; and SwiftUI cells off the canvas, kept by
    /// key so a line scrolling back in finds its view tree built and only diffs it.
    private var cells: [String: Cell] = [:]
    private var spareRows: [Cell] = []
    private var spareHosts: [String: Cell] = [:]
    private var spareOrder: [String] = []
    private var motions: [String: Motion] = [:]
    private var ghosts: [String: Ghost] = [:]
    private var began: CFTimeInterval = 0
    /// How long lines that stay wait for those leaving to be mostly gone, and when all is still.
    private var hold = 0.0
    private var ends = 0.0
    private var link: CADisplayLink?
    var scrollRequest = 0
    var focus: String?
    var entered: (String) -> Void = { _ in }
    var dropped: () -> Void = {}
    private var observers: [NSObjectProtocol] = []
    /// Where the view was when the cells were last placed.
    private var scrolled = NSPoint.zero

    // Motion, after the website's choreography.
    private static let spring = Spring(duration: 0.36, bounce: 0)
    private static let settle = spring.settlingDuration(target: 1.0, epsilon: 0.0005)
    private static let out = 0.12
    private static let rise = 0.38
    private static let blur = 4.0
    /// Widthwise a forming line settles like a gel, a touch past its width and back; heightwise
    /// it only ever grows, so it never reaches the lines above and below.
    private static let gel = Spring(duration: 0.44, bounce: 0.24)
    private static let sag = Spring(duration: 0.52, bounce: 0)
    private static let formed = max(
      rise, gel.settlingDuration(target: 1.0, epsilon: 0.0005),
      sag.settlingDuration(target: 1.0, epsilon: 0.0005))
    private static let fadeOut = UnitCurve.bezier(
      startControlPoint: UnitPoint(x: 0.2, y: 0), endControlPoint: UnitPoint(x: 0, y: 1))
    private static let growIn = UnitCurve.bezier(
      startControlPoint: UnitPoint(x: 0.2, y: 0.8), endControlPoint: UnitPoint(x: 0.2, y: 1))

    init(store: Store) { self.store = store }

    func attach(_ scroll: NSScrollView, _ canvas: Canvas) {
      self.scroll = scroll
      self.canvas = canvas
      sizer.sizingOptions = []
      let center = NotificationCenter.default
      // A live scroll holds back scans and graph updates (Store.moving) until it settles.
      observers.append(
        center.addObserver(
          forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.store.scrolling = true } })
      observers.append(
        center.addObserver(
          forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.store.scrolling = false } })
      // Keyboard navigation and the scroller move the list without a live scroll.
      scroll.contentView.postsBoundsChangedNotifications = true
      observers.append(
        center.addObserver(
          forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            self.store.lastMovement = .now
            // A resize changes the bounds' size and is laid out by `fit`; only a scroll tiles here.
            if self.scroll?.contentView.bounds.origin != self.scrolled { self.tile() }
          }
        })
    }

    func detach() {
      observers.forEach(NotificationCenter.default.removeObserver)
      observers = []
      stop()
      store.scrolling = false
    }

    /// Shows new lines, refreshing the cells on the canvas in place.
    func show(_ next: [TableLine], single: Bool, gap: Double, inset: Double) {
      lines = next
      self.single = single
      self.gap = gap
      self.inset = inset
      // Free-form lines may have changed: they're measured again.
      measured.removeAll(keepingCapacity: true)
      let shown = Set(cells.keys)
      layout(force: true)
      // New cells were filled as they were made.
      for (key, cell) in cells where shown.contains(key) {
        if let i = slot[key] { fill(cell, placed[i].line) }
      }
    }

    /// Follows the scroll view's width.
    func fit() {
      guard let scroll else { return }
      if scroll.contentView.bounds.width != width { layout(force: false) } else { tile() }
    }

    /// Places the lines for the current width, changing the column count if the room calls for
    /// it.
    private func layout(force: Bool) {
      guard let scroll, let canvas else { return }
      let next = scroll.contentView.bounds.width
      guard force || next != width else { return }
      let count =
        single || next <= 0 ? 1 : ListFlow.columns(room: next - 2 * inset, current: columns)
      if let columns, count != columns, width > 0, !placed.isEmpty, canvas.window != nil,
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      {
        rearrange(count, width: next)
      } else {
        let changed = count != columns
        columns = count
        width = next
        place()
        if changed { stop() }
        tile()
      }
    }

    private func place() {
      guard let canvas else { return }
      let result = ListFlow.place(
        lines, columns: columns ?? 1, width: width, inset: inset, gap: gap, height: height)
      placed = result.placed
      slot = Dictionary(
        placed.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
      let size = NSSize(width: width, height: result.height)
      if canvas.frame.size != size { canvas.setFrameSize(size) }
    }

    private func height(_ i: Int, _ width: Double) -> Double {
      let line = lines[i]
      if let height = line.height { return height }
      guard case .view(let content) = line.content else { return WorkRowView.height }
      let key = line.sizing ?? line.id
      let width = max(1, width)
      if let hit = measured[key], hit.width == width { return hit.height }
      sizer.rootView = content()
      let fit = sizer.sizeThatFits(in: CGSize(width: width, height: 100_000))
      let height = Double(max(1, fit.height))
      measured[key] = (width, height)
      return height
    }

    // MARK: Changing the column count

    private func rearrange(_ count: Int, width next: Double) {
      guard let scroll else { return }
      let now = CACurrentMediaTime()
      let t = now - began
      // What's on screen now, mid-flight or not.
      var was: [String: (shown: Shown, column: Int)] = [:]
      for p in placed { was[p.key] = (shown(p, t), p.column) }
      let clip = scroll.contentView
      let top = clip.bounds.minY + scroll.contentInsets.top
      let before = clip.bounds.minY
      // The line at the top of the view stays at the top of the view.
      var anchor: (key: String, offset: Double)?
      if before > -scroll.contentInsets.top + 0.5 {
        let order = placed.sorted { $0.line < $1.line }
        if let p = order.first(where: {
          if case .echo = lines[$0.line].flow { return false }
          return (was[$0.key]?.shown.frame.maxY ?? 0) > top + 1
        }), let shown = was[p.key]?.shown {
          anchor = (p.key, shown.frame.minY - top)
        }
      }
      columns = count
      width = next
      place()
      if let anchor, let i = slot[anchor.key] {
        var bounds = clip.bounds
        bounds.origin.y = placed[i].frame.minY - anchor.offset - scroll.contentInsets.top
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
      }
      let delta = clip.bounds.minY - before

      // Lines no longer placed fade where they stood.
      var fading: [String: Ghost] = [:]
      for (key, ghost) in ghosts {
        let alpha = ghostShown(ghost, t)?.alpha ?? 0
        if alpha > 0.05 {
          fading[key] = Ghost(
            cell: ghost.cell, frame: ghost.frame.offsetBy(dx: 0, dy: delta), faded: alpha)
        } else {
          recycle(key, ghost.cell)
        }
      }
      for (key, cell) in cells where slot[key] == nil {
        cells[key] = nil
        if let old = was[key], old.shown.alpha > 0.05 {
          fading[key] = Ghost(
            cell: cell, frame: old.shown.frame.offsetBy(dx: 0, dy: delta), faded: old.shown.alpha)
        } else {
          recycle(key, cell)
        }
      }
      ghosts = fading

      motions = [:]
      var stayers: [(from: CGRect, to: CGRect, bounds: CGRect)] = []
      var movers: [Int] = []
      var visible = false
      for (i, p) in placed.enumerated() {
        guard let old = was[p.key] else {
          movers.append(i)
          motions[p.key] = .move(shift: .zero, size: p.frame.size, faded: 0, arrival: 0)
          continue
        }
        let shift = CGVector(
          dx: old.shown.frame.minX - p.frame.minX, dy: old.shown.frame.minY - p.frame.minY + delta)
        let leaving =
          old.shown.alpha < 0.98 || (old.column != p.column && old.column >= 0 && p.column >= 0)
        if leaving {
          let faded = old.shown.alpha > 0.05 ? old.shown.alpha : 0
          if faded > 0 { visible = true }
          movers.append(i)
          motions[p.key] = .move(
            shift: shift, size: old.shown.frame.size, faded: faded, arrival: 0)
        } else if abs(shift.dx) >= 0.5 || abs(shift.dy) >= 0.5
          || abs(old.shown.frame.width - p.frame.width) >= 0.5
        {
          motions[p.key] = .stay(shift: shift, width: old.shown.frame.width)
          let from = CGRect(
            x: p.frame.minX + shift.dx, y: p.frame.minY + shift.dy, width: old.shown.frame.width,
            height: p.frame.height)
          stayers.append((from, p.frame, from.union(p.frame)))
        }
      }
      hold = !ghosts.isEmpty || visible ? 0.07 : 0

      // An arriving unit waits until no staying line, on its way home, will cross its place again.
      // Only units near the view are worked out; the rest arrive unseen.
      let near = clip.bounds.insetBy(dx: 0, dy: -clip.bounds.height)
      var units: [Int: (rect: CGRect, column: Int)] = [:]
      for i in movers {
        let p = placed[i]
        let rect = units[p.unit].map { $0.rect.union(p.frame) } ?? p.frame
        units[p.unit] = (rect, min(units[p.unit]?.column ?? p.column, p.column))
      }
      let order = units.sorted {
        $0.value.column != $1.value.column
          ? $0.value.column < $1.value.column : $0.value.rect.minY < $1.value.rect.minY
      }
      var arrivals: [Int: Double] = [:]
      for (k, unit) in order.enumerated() {
        let clear =
          unit.value.rect.intersects(near)
          ? self.clear(unit.value.rect, of: stayers) : max(Self.out, hold)
        arrivals[unit.key] = clear + min(Double(k) * 0.018, 0.14)
      }
      ends = hold + Self.settle
      for i in movers {
        let p = placed[i]
        guard case .move(let shift, let size, let faded, _) = motions[p.key] else { continue }
        let arrival = arrivals[p.unit] ?? Self.out
        motions[p.key] = .move(shift: shift, size: size, faded: faded, arrival: arrival)
        ends = max(ends, arrival + Self.formed)
      }
      began = now
      start()
      tile()
    }

    /// When a unit arriving at `place` can appear: after the leaving lines have faded, and after
    /// the spring has carried every staying line past it for the last time.
    private func clear(_ place: CGRect, of stayers: [(from: CGRect, to: CGRect, bounds: CGRect)])
      -> Double
    {
      // It starts at 96% of its size, so its first frame is that much inside its place.
      let r = place.insetBy(dx: place.width * 0.02, dy: place.height * 0.02)
      var share = 0.0
      for s in stayers where s.bounds.intersects(r) {
        var t = 1.0
        while t >= share {
          let l = s.from.minX + (s.to.minX - s.from.minX) * t
          let w = s.from.width + (s.to.width - s.from.width) * t
          let y = s.from.minY + (s.to.minY - s.from.minY) * t
          let h = s.from.height + (s.to.height - s.from.height) * t
          if min(l + w, r.maxX) - max(l, r.minX) > 0 && min(y + h, r.maxY) - max(y, r.minY) > 0 {
            share = t + 0.01
            break
          }
          t -= 0.01
        }
      }
      return max(Self.out, hold + (share > 0 ? reach(min(share, 0.999)) : 0))
    }

    /// The time the spring takes to cover `share` of its way.
    private func reach(_ share: Double) -> Double {
      var low = 0.0
      var high = Self.settle
      for _ in 0..<24 {
        let mid = (low + high) / 2
        if progress(mid) < share { low = mid } else { high = mid }
      }
      return high
    }

    private func progress(_ t: Double) -> Double {
      t <= 0 ? 0 : t >= Self.settle ? 1 : Self.spring.value(target: 1.0, time: t)
    }

    private func shown(_ p: ListFlow.Placed, _ t: Double) -> Shown {
      switch motions[p.key] {
      case nil:
        return Shown(frame: p.frame)
      case .stay(let shift, let width):
        let s = progress(t - hold)
        return Shown(
          frame: CGRect(
            x: p.frame.minX + shift.dx * (1 - s), y: p.frame.minY + shift.dy * (1 - s),
            width: width + (p.frame.width - width) * s, height: p.frame.height))
      case .move(let shift, let size, let faded, let arrival):
        let out = Self.out * faded
        if t < out {
          let from = CGRect(
            origin: CGPoint(x: p.frame.minX + shift.dx, y: p.frame.minY + shift.dy), size: size)
          return dissolve(from, faded, Self.fadeOut.value(at: t / out))
        }
        guard t >= arrival else { return Shown(frame: p.frame, alpha: 0) }
        return form(p.frame, t - arrival)
      }
    }

    /// Leaving: the line softens, draws in a little and fades.
    private func dissolve(_ frame: CGRect, _ faded: Double, _ u: Double) -> Shown {
      Shown(
        frame: frame, alpha: faded * (1 - u),
        scale: CGSize(width: 1 - 0.03 * u, height: 1 - 0.06 * u), blur: Self.blur * u,
        bend: -0.12 * u)
    }

    /// Arriving, `r` seconds in: the line comes into focus through a slight lens and settles to
    /// its width.
    private func form(_ frame: CGRect, _ r: Double) -> Shown {
      let u = Self.growIn.value(at: min(1, r / Self.rise))
      return Shown(
        frame: frame, alpha: min(1, u / 0.4),
        scale: CGSize(
          width: 0.95 + 0.05 * Self.gel.value(target: 1.0, time: r),
          height: min(1, 0.92 + 0.08 * Self.sag.value(target: 1.0, time: r))),
        blur: Self.blur * pow(1 - u, 1.6), bend: 0.2 * (1 - u) * (1 - u))
    }

    private func ghostShown(_ ghost: Ghost, _ t: Double) -> Shown? {
      let out = Self.out * ghost.faded
      return t >= out ? nil : dissolve(ghost.frame, ghost.faded, Self.fadeOut.value(at: t / out))
    }

    private func start() {
      guard link == nil, let screen = canvas?.window?.screen ?? NSScreen.main else { return }
      let link = screen.displayLink(target: self, selector: #selector(step))
      link.add(to: .main, forMode: .common)
      self.link = link
    }

    private func stop() {
      link?.invalidate()
      link = nil
      motions = [:]
      for (key, ghost) in ghosts { recycle(key, ghost.cell) }
      ghosts = [:]
    }

    @objc private func step(_ link: CADisplayLink) {
      if CACurrentMediaTime() - began > ends {
        stop()
      }
      tile()
    }

    // MARK: Cells

    /// Puts cells on the canvas for the lines near the view, where they're drawn this frame, and
    /// takes the rest off.
    func tile() {
      guard let canvas, let scroll else { return }
      scrolled = scroll.contentView.bounds.origin
      let t = CACurrentMediaTime() - began
      let view = scroll.contentView.bounds
      let region = view.union(
        canvas.preparedContentRect.intersection(view.insetBy(dx: 0, dy: -view.height)))
      var keep = Set<String>()
      let moving = !motions.isEmpty
      for p in placed {
        let s = moving ? shown(p, t) : Shown(frame: p.frame)
        guard s.frame.intersects(region) || (moving && p.frame.intersects(region)) else { continue }
        keep.insert(p.key)
        let cell = cells[p.key] ?? make(p)
        cell.apply(s)
      }
      for (key, cell) in cells where !keep.contains(key) {
        cells[key] = nil
        recycle(key, cell)
      }
      for (key, ghost) in ghosts {
        if let shown = ghostShown(ghost, t), shown.alpha > 0.001 {
          ghost.cell.apply(shown)
        } else {
          ghosts[key] = nil
          recycle(key, ghost.cell)
        }
      }
    }

    private func make(_ p: ListFlow.Placed) -> Cell {
      if let ghost = ghosts.removeValue(forKey: p.key) { recycle(p.key, ghost.cell) }
      let cell: Cell
      switch lines[p.line].content {
      case .work:
        cell = spareRows.popLast() ?? Cell(WorkRowView())
      case .view:
        if let spare = spareHosts.removeValue(forKey: p.key) {
          spareOrder.removeAll { $0 == p.key }
          cell = spare
        } else {
          let host = NSHostingView(rootView: AnyView(EmptyView()))
          // The list sets each cell's frame. Constraints from the host would only cost a solve.
          host.sizingOptions = []
          cell = Cell(host)
        }
      }
      fill(cell, p.line)
      canvas?.addSubview(cell)
      cells[p.key] = cell
      return cell
    }

    private func recycle(_ key: String, _ cell: Cell) {
      cell.removeFromSuperview()
      cell.apply(Shown(frame: cell.frame))
      if cell.content is WorkRowView {
        if spareRows.count < 24 { spareRows.append(cell) }
      } else {
        spareHosts[key] = cell
        spareOrder.append(key)
        if spareOrder.count > 80 { spareHosts[spareOrder.removeFirst()] = nil }
      }
    }

    private func fill(_ cell: Cell, _ line: Int) {
      switch lines[line].content {
      case .work(let w, let reason, let showPID):
        (cell.content as? WorkRowView)?.show(w, reason: reason, showPID: showPID, store: store)
      case .view(let content):
        (cell.content as? NSHostingView<AnyView>)?.rootView = AnyView(content())
      }
    }

    // MARK: Finding lines

    func reveal(_ id: String) {
      guard let scroll, let i = slot[id] else { return }
      let frame = placed[i].frame
      let clip = scroll.contentView
      let top = clip.bounds.minY + scroll.contentInsets.top
      let bottom = clip.bounds.maxY - scroll.contentInsets.bottom
      var bounds = clip.bounds
      if frame.minY < top {
        bounds.origin.y = frame.minY - scroll.contentInsets.top
      } else if frame.maxY > bottom {
        bounds.origin.y = frame.maxY - clip.bounds.height + scroll.contentInsets.bottom
      } else {
        return
      }
      clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
      scroll.reflectScrolledClipView(clip)
    }

    func section(at point: NSPoint) -> String? {
      for (key, cell) in cells where cell.frame.contains(point) {
        if let i = slot[key] { return lines[placed[i].line].section }
      }
      return nil
    }
  }
}
