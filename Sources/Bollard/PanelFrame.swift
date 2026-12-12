import AppKit
import SwiftUI

struct ResizeEdges: OptionSet {
  let rawValue: Int
  static let left = ResizeEdges(rawValue: 1)
  static let right = ResizeEdges(rawValue: 2)
  static let top = ResizeEdges(rawValue: 4)
  static let bottom = ResizeEdges(rawValue: 8)
  static let all: ResizeEdges = [.left, .right, .top, .bottom]
}

/// The panel's content with invisible strips along its edges that resize it. A borderless window
/// has no frame for AppKit to resize by, so the panel draws its own.
final class PanelFrame: NSView {
  init(content: NSView) {
    // Laid out in a nominal 100 × 100 box; the autoresizing masks stretch everything with the
    // panel. The box comes first, or growing into it would push the far handles out of view.
    let size: Double = 100
    super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
    content.frame = bounds
    content.autoresizingMask = [.width, .height]
    addSubview(content)
    let edge: Double = 5
    let corner: Double = 18
    let handles: [(ResizeEdges, NSCursor.FrameResizePosition, NSView.AutoresizingMask)] = [
      (.left, .left, [.height, .maxXMargin]),
      (.right, .right, [.height, .minXMargin]),
      (.top, .top, [.width, .minYMargin]),
      (.bottom, .bottom, [.width, .maxYMargin]),
      ([.top, .left], .topLeft, [.minYMargin, .maxXMargin]),
      ([.top, .right], .topRight, [.minYMargin, .minXMargin]),
      ([.bottom, .left], .bottomLeft, [.maxYMargin, .maxXMargin]),
      ([.bottom, .right], .bottomRight, [.maxYMargin, .minXMargin]),
    ]
    for (edges, position, mask) in handles {
      let x =
        edges.contains(.left)
        ? 0 : edges.contains(.right) ? size - (edges == .right ? edge : corner) : corner
      let y =
        edges.contains(.bottom)
        ? 0 : edges.contains(.top) ? size - (edges == .top ? edge : corner) : corner
      let w =
        edges == .left || edges == .right
        ? edge : edges == .top || edges == .bottom ? size - corner * 2 : corner
      let h =
        edges == .top || edges == .bottom
        ? edge : edges == .left || edges == .right ? size - corner * 2 : corner
      let handle = ResizeHandle(edges: edges, position: position)
      handle.frame = NSRect(x: x, y: y, width: w, height: h)
      handle.autoresizingMask = mask
      addSubview(handle)
    }
  }
  required init?(coder: NSCoder) { fatalError() }
}

private final class ResizeHandle: NSView {
  let edges: ResizeEdges
  let cursor: NSCursor

  init(edges: ResizeEdges, position: NSCursor.FrameResizePosition) {
    self.edges = edges
    cursor = NSCursor.frameResize(position: position, directions: .all)
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { fatalError() }

  private var panel: MenuPanel? { window as? MenuPanel }
  private var enabled: Bool {
    guard let panel else { return false }
    return panel.resizableEdges().isSuperset(of: edges)
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    enabled ? super.hitTest(point) : nil
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  // A floating panel is rarely the key window, and cursor rects only work in the key window, so
  // the cursor follows a tracking area that is always active.
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { if enabled { cursor.set() } }
  override func mouseMoved(with event: NSEvent) { if enabled { cursor.set() } }
  override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

  override func mouseDown(with event: NSEvent) {
    guard let panel, enabled else { return }
    let start = NSEvent.mouseLocation
    let original = panel.frame
    let (minimum, maximum) = panel.resizeLimits()
    func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
      max(low, min(value, max(low, high)))
    }
    panel.resizeBegan()
    while var next = panel.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
      // Laying out a wider list takes longer than a trackpad frame, so jump to the newest pointer
      // position instead of replaying every event in between: the edge never trails the pointer.
      while next.type != .leftMouseUp,
        let newer = panel.nextEvent(
          matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast, inMode: .eventTracking,
          dequeue: true)
      {
        next = newer
      }
      cursor.set()
      let now = NSEvent.mouseLocation
      let dx = now.x - start.x
      let dy = now.y - start.y
      var frame = original
      if edges.contains(.left) {
        frame.size.width = clamp(original.width - dx, minimum.width, maximum.width)
        frame.origin.x = original.maxX - frame.width
      }
      if edges.contains(.right) {
        frame.size.width = clamp(original.width + dx, minimum.width, maximum.width)
      }
      if edges.contains(.bottom) {
        frame.size.height = clamp(original.height - dy, minimum.height, maximum.height)
        frame.origin.y = original.maxY - frame.height
      }
      if edges.contains(.top) {
        frame.size.height = clamp(original.height + dy, minimum.height, maximum.height)
      }
      if frame != panel.frame { panel.setFrame(frame, display: true) }
      if next.type == .leftMouseUp { break }
    }
    panel.resizeEnded()
  }
}

/// An empty stretch of the panel that moves it when dragged. A click without a drag does
/// nothing, so the stretch can sit behind controls and under gaps between them.
struct WindowGrip: NSViewRepresentable {
  func makeNSView(context: Context) -> GripView { GripView() }
  func updateNSView(_ view: GripView, context: Context) {}

  final class GripView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
      guard let panel = window as? MenuPanel else { return }
      let start = NSEvent.mouseLocation
      while let next = panel.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
        if next.type == .leftMouseUp { return }
        let now = NSEvent.mouseLocation
        if hypot(now.x - start.x, now.y - start.y) > 3 {
          panel.grab(event)
          return
        }
      }
    }
  }
}

/// Moves a window along a spring one display frame at a time, so the motion runs at the
/// screen's own refresh rate, 120 Hz on ProMotion, rather than on a timer. A new target mid-flight
/// keeps the current velocity, so docking right after floating curves back instead of stopping.
@MainActor final class WindowSpring: NSObject {
  private weak var window: NSWindow?
  /// Settles in about 0.45 s with a whisper of overshoot, like a sheet coming to rest.
  private let spring = Spring(duration: 0.45, bounce: 0.14)
  private var value = CGRect.zero.animatableData
  private var velocity = CGRect.zero.animatableData
  private var target = CGRect.zero.animatableData
  private var link: CADisplayLink?
  private var previous: CFTimeInterval = 0

  init(window: NSWindow) { self.window = window }

  var isMoving: Bool { link != nil }

  func move(to frame: CGRect) {
    guard let window else { return }
    target = frame.animatableData
    guard link == nil else { return }
    value = window.frame.animatableData
    velocity = .zero
    previous = 0
    let link = window.displayLink(target: self, selector: #selector(step))
    link.add(to: .main, forMode: .common)
    self.link = link
  }
  func stop() {
    link?.invalidate()
    link = nil
  }

  @objc private func step(_ link: CADisplayLink) {
    guard let window else { return stop() }
    // A stalled frame advances by at most two refreshes, so a hitch never becomes a jump.
    let delta =
      previous == 0 ? link.duration : min(link.targetTimestamp - previous, link.duration * 2)
    previous = link.targetTimestamp
    spring.update(value: &value, velocity: &velocity, target: target, deltaTime: delta)
    var frame = CGRect.zero
    let settled =
      (target - value).magnitudeSquared < 0.01 && velocity.magnitudeSquared < 0.25
    frame.animatableData = settled ? target : value
    // Moving without resizing skips layout, which keeps each frame to a window-server update.
    if abs(frame.width - window.frame.width) < 0.5 && abs(frame.height - window.frame.height) < 0.5
    {
      window.setFrameOrigin(frame.origin)
    } else {
      window.setFrame(frame, display: true)
    }
    if settled { stop() }
  }
}
