import AppKit
import PulseDeckCore
import PulseDeckMac

final class MenuBarController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let overlay: OverlayController
    private let onSettings: () -> Void
    private let onDiagnostics: () -> Void
    private let onQuit: () -> Void
    private let visibilityItem = NSMenuItem(title: "Show / Hide \(ProductIdentity.appName)", action: #selector(toggleVisibility), keyEquivalent: "")
    private let clickThroughItem = NSMenuItem(title: "Click-through", action: #selector(toggleClickThrough), keyEquivalent: "")

    init(overlay: OverlayController, onSettings: @escaping () -> Void,
         onDiagnostics: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.overlay = overlay
        self.onSettings = onSettings
        self.onDiagnostics = onDiagnostics
        self.onQuit = onQuit
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        item.button?.image = NSImage(systemSymbolName: "waveform.path", accessibilityDescription: ProductIdentity.appName)
        item.button?.toolTip = "\(ProductIdentity.appName) - menu recovery is always available"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        for entry in [visibilityItem, clickThroughItem,
                      NSMenuItem.separator(),
                      NSMenuItem(title: "Settings…", action: #selector(settings), keyEquivalent: ","),
                      NSMenuItem(title: "Diagnostics…", action: #selector(diagnostics), keyEquivalent: ""),
                      NSMenuItem.separator(),
                      NSMenuItem(title: "Quit \(ProductIdentity.appName)", action: #selector(quit), keyEquivalent: "q")] {
            entry.target = self
            menu.addItem(entry)
        }
        item.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        clickThroughItem.state = overlay.preferences.clickThrough ? .on : .off
        let shortcut = overlay.preferences.shortcut
        // A Carbon collision never disables this menu action. Keep its menu shortcut
        // available, using Cocoa special scalars rather than display labels.
        clickThroughItem.keyEquivalent = ShortcutPresentation.keyEquivalent(for: shortcut.keyCode) ?? ""
        clickThroughItem.keyEquivalentModifierMask = ShortcutPresentation.modifiers(for: shortcut)
    }

    @objc private func toggleVisibility() { overlay.toggleVisibility() }
    @objc private func toggleClickThrough() { overlay.toggleClickThrough() }
    @objc private func settings() { onSettings() }
    @objc private func diagnostics() { onDiagnostics() }
    @objc private func quit() { onQuit() }
    deinit { NSStatusBar.system.removeStatusItem(item) }
}
