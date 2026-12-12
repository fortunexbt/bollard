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
  let id: String
  /// Points, without the gap between lines. Nil measures the content at the list's width.
  let height: Double?
  /// The section a dragged section header moves to when it passes over this line.
  var section: String?
  let content: Content
}

/// A list drawn by AppKit's table view instead of a SwiftUI stack.
///
/// The table scrolls by moving already-drawn layers, keeps only the visible lines alive and
/// recycles a few cells as lines scroll in. So a fling costs no SwiftUI layout at all, and
/// showing a page builds the dozen lines on screen rather than every line on the page.
struct WorkTable: NSViewRepresentable {
  let store: Store
  let lines: [TableLine]
  /// Room under the last line, for the floating page bar.
  let bottomInset: Double
  /// Changes ask the list to return to the top.
  let scrollRequest: Int
  /// The line to keep in view.
  let focus: String?
  /// A dragged section header passed over a line of this section.
  var entered: (String) -> Void = { _ in }
  /// A dragged section header was let go.
  var dropped: () -> Void = {}

  static let gap = 1.0
  static let inset = 9.0

  /// A cell's content frame. Not `insetBy`, which makes a cell narrower than the inset `.null`,
  /// an origin near 2^44 that Auto Layout rejects.
  static func content(of bounds: NSRect) -> NSRect {
    NSRect(x: inset, y: 0, width: max(0, bounds.width - 2 * inset), height: bounds.height)
  }

  func makeCoordinator() -> Coordinator { Coordinator(store: store) }

  func makeNSView(context: Context) -> NSScrollView {
    let table = Table()
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.selectionHighlightStyle = .none
    table.intercellSpacing = NSSize(width: 0, height: Self.gap)
    table.gridStyleMask = []
    table.focusRingType = .none
    table.usesAutomaticRowHeights = false
    table.allowsColumnResizing = false
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    let column = NSTableColumn(identifier: .init("line"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    table.coordinator = context.coordinator
    table.registerForDraggedTypes([NSPasteboard.PasteboardType(sectionType.identifier)])

    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.horizontalScrollElasticity = .none
    scroll.automaticallyAdjustsContentInsets = false
    scroll.documentView = table
    context.coordinator.attach(scroll, table)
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
    coordinator.show(lines)
    if coordinator.scrollRequest != scrollRequest {
      coordinator.scrollRequest = scrollRequest
      scroll.contentView.scroll(to: NSPoint(x: 0, y: -insets.top))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    if coordinator.focus != focus {
      coordinator.focus = focus
      if let focus, let row = coordinator.index[focus] {
        coordinator.table?.scrollRowToVisible(row)
      }
    }
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    coordinator.detach()
  }

  /// Keeps the store's arrow keys and typing in the search field: the table never takes focus.
  final class Table: NSTableView {
    weak var coordinator: Coordinator?
    override var acceptsFirstResponder: Bool { false }
    // Section headers are dragged to reorder a page. A row takes the drag for its section, so the
    // page rearranges live under the pointer.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard let coordinator else { return [] }
      let row = self.row(at: convert(sender.draggingLocation, from: nil))
      if let section = coordinator.section(at: row) { coordinator.entered(section) }
      return .move
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      coordinator?.dropped()
      return true
    }
    override func draggingEnded(_ sender: NSDraggingInfo) { coordinator?.dropped() }
    // Clicks belong to the SwiftUI content in each line, not to table selection.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    { true }
  }

  /// A line's cell: one SwiftUI host, kept for its line as it scrolls in and out.
  final class Cell: NSView {
    let host = NSHostingView(rootView: AnyView(EmptyView()))
    var line: String?
    override init(frame: NSRect) {
      super.init(frame: frame)
      // The table sets each cell's frame. Constraints from the host would only cost a solve.
      host.sizingOptions = []
      host.translatesAutoresizingMaskIntoConstraints = true
      host.autoresizingMask = [.width, .height]
      host.frame = WorkTable.content(of: bounds)
      addSubview(host)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
      super.layout()
      host.frame = WorkTable.content(of: bounds)
    }
  }

  /// A workload's cell: its AppKit row, inset like the SwiftUI lines.
  final class WorkRow: NSView {
    let row = WorkRowView()
    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(row)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
      super.layout()
      row.frame = WorkTable.content(of: bounds)
    }
  }

  /// A plain row: no selection, no separators, nothing drawn but the cell.
  final class LineRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}
    override var isEmphasized: Bool {
      get { false }
      set {}
    }
  }

  @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let store: Store
    private(set) weak var table: NSTableView?
    private weak var scroll: NSScrollView?
    private var lines: [TableLine] = []
    /// Row for each line's identity.
    private(set) var index: [String: Int] = [:]
    /// Measured heights of free-form lines, by identity and width.
    private var measured: [String: (width: Double, height: Double)] = [:]
    private let sizer = NSHostingController(rootView: AnyView(EmptyView()))
    var scrollRequest = 0
    var focus: String?
    var entered: (String) -> Void = { _ in }
    var dropped: () -> Void = {}
    func section(at row: Int) -> String? { lines.indices.contains(row) ? lines[row].section : nil }
    private var observers: [NSObjectProtocol] = []

    init(store: Store) { self.store = store }

    func attach(_ scroll: NSScrollView, _ table: NSTableView) {
      self.scroll = scroll
      self.table = table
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
        ) { [weak self] _ in MainActor.assumeIsolated { self?.store.lastMovement = .now } })
    }

    func detach() {
      observers.forEach(NotificationCenter.default.removeObserver)
      observers = []
      store.scrolling = false
    }

    /// Shows new lines. Same identities in the same order refresh only the lines on screen;
    /// anything else reloads, which also builds only the lines on screen.
    func show(_ next: [TableLine]) {
      guard let table else { return }
      let same = next.count == lines.count && zip(next, lines).allSatisfy { $0.id == $1.id }
      lines = next
      measured = measured.filter { id, _ in next.contains { $0.id == id && $0.height == nil } }
      if same {
        let visible = table.rows(in: table.visibleRect)
        for row in visible.lowerBound..<visible.upperBound {
          if let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) {
            fill((view as? WorkRow)?.row ?? view, row)
          }
        }
        let free = IndexSet(lines.indices.filter { lines[$0].height == nil })
        if !free.isEmpty {
          for row in free { measured[lines[row].id] = nil }
          table.noteHeightOfRows(withIndexesChanged: free)
        }
      } else {
        index = Dictionary(
          lines.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        table.reloadData()
      }
    }

    private func fill(_ view: NSView, _ row: Int) {
      let line = lines[row]
      switch line.content {
      case .work(let w, let reason, let showPID):
        (view as? WorkRowView)?.show(w, reason: reason, showPID: showPID, store: store)
      case .view(let content):
        (view as? Cell)?.host.rootView = AnyView(content())
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      let line = lines[row]
      if let height = line.height { return height }
      guard case .view(let content) = line.content else { return WorkRowView.height }
      let width = max(1, tableView.bounds.width - 2 * WorkTable.inset)
      if let hit = measured[line.id], hit.width == width { return hit.height }
      sizer.rootView = content()
      let height = max(1, sizer.sizeThatFits(in: CGSize(width: width, height: 100_000)).height)
      measured[line.id] = (width, height)
      return height
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      let view: NSView
      switch lines[row].content {
      case .work:
        let id = NSUserInterfaceItemIdentifier("work")
        view =
          tableView.makeView(withIdentifier: id, owner: nil)
          ?? {
            let made = WorkRow()
            made.identifier = id
            return made
          }()
        fill((view as? WorkRow)?.row ?? view, row)
        return view
      case .view:
        // Each SwiftUI line keeps its own cell. A line scrolling back in finds its view tree
        // already built and only diffs it, instead of building headers and menus from scratch.
        let id = NSUserInterfaceItemIdentifier("cell:" + lines[row].id)
        view =
          tableView.makeView(withIdentifier: id, owner: nil)
          ?? {
            let made = Cell()
            made.identifier = id
            return made
          }()
      }
      fill(view, row)
      return view
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
      tableView.makeView(withIdentifier: .init("row"), owner: nil) as? LineRow
        ?? {
          let view = LineRow()
          view.identifier = .init("row")
          return view
        }()
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableViewColumnDidResize(_ notification: Notification) {
      guard let table else { return }
      let free = IndexSet(lines.indices.filter { lines[$0].height == nil })
      if !free.isEmpty { table.noteHeightOfRows(withIndexesChanged: free) }
    }
  }
}
