import AppKit
import SwiftUI

/// How large the panel draws. ⌘= and ⌘− step through the sizes and ⌘0 returns to the standard
/// one. The panel always lays out at its standard size and is scaled as a whole, so every page
/// keeps its proportions at any size.
@MainActor @Observable final class PanelZoom {
  static let levels: [Double] = [0.75, 0.8, 0.85, 0.9, 0.95, 1, 1.1, 1.2, 1.3, 1.4, 1.5]
  private let saves: Bool
  /// The size you chose.
  private(set) var level: Double {
    didSet { if saves { UserDefaults.standard.set(level, forKey: "zoom") } }
  }
  /// The size in use: the chosen one, reduced when the screen can't fit it.
  var applied = 1.0
  /// Places the panel again after a change. Set by the app delegate.
  @ObservationIgnored var changed: () -> Void = {}

  init(saves: Bool = false) {
    self.saves = saves
    let saved = saves ? UserDefaults.standard.object(forKey: "zoom") as? Double ?? 1 : 1
    level = Self.levels.min { abs($0 - saved) < abs($1 - saved) } ?? 1
  }

  /// ⌘= or ⌘+ zooms in, ⌘− out and ⌘0 resets, on any keyboard layout and the keypad.
  /// Returns false for any other key.
  func handle(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(
      [.shift, .numericPad, .function])
    guard flags == .command, let key = event.charactersIgnoringModifiers else { return false }
    switch key {
    case "=", "+": step(1)
    case "-", "_": step(-1)
    case "0": reset()
    default: return false
    }
    return true
  }
  var canZoomIn: Bool { level < Self.levels.last ?? 1 }
  var canZoomOut: Bool { level > Self.levels.first ?? 1 }
  func step(_ direction: Int) {
    let index = Self.levels.firstIndex(of: level) ?? 5
    level = Self.levels[max(0, min(index + direction, Self.levels.count - 1))]
    changed()
  }
  func reset() {
    level = 1
    changed()
  }

  /// The largest size up to `level` that fits the screen. A panel you widened still zooms to at
  /// least its standard scale, and keeps room for its pages when taller than the screen allows.
  func fit(_ screen: CGRect, width: Double = Theme.width) -> Double {
    let safe = screen.insetBy(dx: 8, dy: 8)
    return min(level, max(1, safe.width / width), max(1, safe.height / 560))
  }
}

/// The panel at the current zoom: laid out at the standard size, then scaled to fill the window.
struct ZoomedPanel: View {
  let store: Store
  let zoom: PanelZoom

  var body: some View {
    GeometryReader { proxy in
      let scale = zoom.applied
      Panel(store: store)
        .environment(zoom)
        .frame(width: proxy.size.width / scale, height: proxy.size.height / scale)
        .scaleEffect(scale, anchor: .topLeading)
    }
  }
}
