import AppKit
import WebKit

/// Keyboard commands must also work while WebKit or the field editor is first responder.
final class BrowserWindow: NSWindow {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard let site = delegate as? SiteWindow else { return super.performKeyEquivalent(with: event) }
    let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
    let key = event.charactersIgnoringModifiers?.lowercased()
    if flags == [.command, .shift], key == "c" {
      site.copyLocation()
      return true
    }
    guard flags == [.command] else { return super.performKeyEquivalent(with: event) }
    switch key {
    case "[": site.web.goBack()
    case "]": site.web.goForward()
    case "r": site.refresh()
    case "l": site.controls.focus()
    case "d": Task { await site.saveLocation() }
    case "o": Task { await site.safari() }
    case "1": site.width = .full
    case "2": site.width = .tablet
    case "3": site.width = .phone
    default: return super.performKeyEquivalent(with: event)
    }
    return true
  }
}

@MainActor
final class SiteToolbar: NSObject, NSToolbarDelegate, NSTextFieldDelegate {
  private weak var browser: SiteWindow?
  private let back = NSToolbarItem(itemIdentifier: .init("Back"))
  private let forward = NSToolbarItem(itemIdentifier: .init("Forward"))
  private let reload = NSToolbarItem(itemIdentifier: .init("Reload"))
  private let address = NSToolbarItem(itemIdentifier: .init("Address"))
  private let size = NSMenuToolbarItem(itemIdentifier: .init("Width"))
  private let pin = NSToolbarItem(itemIdentifier: .init("Pin"))
  private let safari = NSToolbarItem(itemIdentifier: .init("Safari"))
  private let more = NSMenuToolbarItem(itemIdentifier: .init("More"))
  private var items: [NSToolbarItem] { [back, forward, reload, address, size, pin, safari, more] }
  let field = NSTextField()

  func install(on browser: SiteWindow) {
    self.browser = browser
    func configure(
      _ item: NSToolbarItem, _ label: String, _ symbol: String, _ action: Selector? = nil
    ) {
      item.label = label
      item.toolTip = label
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
      item.autovalidates = false
      item.isBordered = true
      item.target = self
      item.action = action
    }
    configure(back, "Back", "chevron.left", #selector(goBack))
    configure(forward, "Forward", "chevron.right", #selector(goForward))
    configure(reload, "Reload (⌘R)", "arrow.clockwise", #selector(refresh))
    back.isNavigational = true
    forward.isNavigational = true
    configure(size, "Preview width", "desktopcomputer")
    configure(pin, "Keep on Top", "pin", #selector(togglePin))
    configure(safari, "Open in Safari (⌘O)", "safari", #selector(openExternally))
    configure(more, "More actions", "ellipsis.circle")
    size.showsIndicator = true
    more.showsIndicator = false
    pin.visibilityPriority = .low
    forward.visibilityPriority = .low
    more.visibilityPriority = .high
    size.menu.autoenablesItems = false
    more.menu.autoenablesItems = false
    for (n, width) in SiteWidth.allCases.enumerated() {
      let item = size.menu.addItem(
        withTitle: width.label, action: #selector(width(_:)), keyEquivalent: String(n + 1))
      item.target = self
      item.image = NSImage(systemSymbolName: width.symbol, accessibilityDescription: nil)
      item.tag = width.rawValue
    }
    for (name, action, key, icon) in [
      ("Back to Start", #selector(home), "", "house"),
      ("Copy Current URL", #selector(copyURL), "c", "doc.on.doc"),
      ("Save in Previews for 24 Hours", #selector(save), "d", "bookmark"),
    ] {
      let item = more.menu.addItem(withTitle: name, action: action, keyEquivalent: key)
      if key == "c" { item.keyEquivalentModifierMask = [.command, .shift] }
      item.target = self
      item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
    }

    field.placeholderString = "Local address or path"
    field.setAccessibilityLabel("Local address or path")
    field.toolTip = "Enter a route on this site (⌘L)"
    field.bezelStyle = .roundedBezel
    field.isBezeled = true
    field.usesSingleLineMode = true
    field.lineBreakMode = .byTruncatingMiddle
    field.font = .systemFont(ofSize: 13)
    field.delegate = self
    field.target = self
    field.action = #selector(submit)
    field.alignment = .center
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let ideal = field.widthAnchor.constraint(equalToConstant: 540)
    ideal.priority = .defaultLow
    NSLayoutConstraint.activate([
      field.widthAnchor.constraint(greaterThanOrEqualToConstant: 124),
      field.widthAnchor.constraint(lessThanOrEqualToConstant: 600), ideal,
    ])
    address.label = "Address"
    address.visibilityPriority = .user
    address.view = field
    address.autovalidates = false

    let toolbar = NSToolbar(identifier: "BollardSite")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.allowsExtensionItems = false
    toolbar.itemIdentifiers = toolbarDefaultItemIdentifiers(toolbar)
    toolbar.isVisible = true
    toolbar.centeredItemIdentifiers = [address.itemIdentifier]
    browser.window.titleVisibility = .hidden
    browser.window.toolbarStyle = .unified
    browser.window.toolbar = toolbar
    sync()
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [
      back.itemIdentifier, forward.itemIdentifier, reload.itemIdentifier,
      .flexibleSpace, address.itemIdentifier, .flexibleSpace, size.itemIdentifier,
      pin.itemIdentifier, safari.itemIdentifier, more.itemIdentifier,
    ]
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarDefaultItemIdentifiers(toolbar)
  }

  func toolbar(
    _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    items.first { $0.itemIdentifier == id }
  }

  func sync() {
    guard let browser else { return }
    let active = !browser.replaced
    if field.currentEditor() == nil { field.stringValue = browser.location.absoluteString }
    field.isEnabled = active
    back.isEnabled = active && browser.canGoBack
    forward.isEnabled = active && browser.canGoForward
    reload.isEnabled = active
    safari.isEnabled = active
    size.isEnabled = active
    size.image = NSImage(
      systemSymbolName: browser.width.symbol, accessibilityDescription: browser.width.label)
    for item in size.menu.items { item.state = item.tag == browser.width.rawValue ? .on : .off }
    let pinned = browser.window.level == .floating
    pin.toolTip = pinned ? "Stop Keeping on Top" : "Keep on Top"
    pin.image = NSImage(
      systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: pin.toolTip)
    more.isEnabled = active
  }

  func focus() {
    guard let browser, !browser.replaced else { return }
    browser.window.makeFirstResponder(field)
    field.selectText(nil)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector)
    -> Bool
  {
    guard commandSelector == #selector(NSResponder.cancelOperation(_:)), let browser else {
      return false
    }
    browser.window.makeFirstResponder(browser.web)
    sync()
    return true
  }

  func controlTextDidEndEditing(_ obj: Notification) {
    Task { @MainActor [weak self] in self?.sync() }
  }

  @objc private func submit() {
    let path = field.stringValue
    browser?.window.makeFirstResponder(browser?.web)
    browser?.go(path)
    sync()
  }
  @objc private func width(_ sender: NSMenuItem) {
    if let width = SiteWidth(rawValue: sender.tag) { browser?.width = width }
  }
  @objc private func goBack() { browser?.web.goBack() }
  @objc private func goForward() { browser?.web.goForward() }
  @objc private func refresh() { browser?.refresh() }
  @objc private func home() { browser?.home() }
  @objc private func copyURL() { browser?.copyLocation() }
  @objc private func togglePin() { browser?.togglePin() }
  @objc private func save() { Task { await browser?.saveLocation() } }
  @objc private func openExternally() { Task { await browser?.safari() } }
}
