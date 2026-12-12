import SwiftUI

/// A vertical scroll view that reports its motion to the store, so scans and graph updates wait
/// for a scroll to settle (`Store.moving`) instead of redrawing rows mid-fling.
struct ListScroll<Content: View>: View {
  let store: Store
  @ViewBuilder var content: Content

  var body: some View {
    ScrollView { content }
      .onScrollPhaseChange { _, phase in store.scrolling = phase.isScrolling }
      // Keyboard navigation, the scroll thumb and accessibility actions move the list without a
      // scroll phase.
      .onScrollGeometryChange(for: Int.self) {
        Int($0.contentOffset.y / 8)
      } action: { _, _ in
        store.lastMovement = .now
      }
      .onDisappear { store.scrolling = false }
  }
}
