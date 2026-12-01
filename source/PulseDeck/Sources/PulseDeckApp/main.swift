import AppKit
import SwiftUI
import PulseDeckMac
import PulseDeckCore

// Diagnose before creating NSApplication: no UI, hooks or permission prompts.
if CommandLine.arguments.contains("--diagnose") {
    FileHandle.standardOutput.write(SensorDiagnostics.run())
    FileHandle.standardOutput.write(Data("\n".utf8))
    exit(0)
}

@MainActor
final class PulseDeckDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var panel: OverlayPanel?
    private var overlay: OverlayController?
    private var menu: MenuBarController?
    private var settingsWindow: NSWindow?
    private var recoveryWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let panel = OverlayPanel()
        let overlay = OverlayController(panel: panel)
        let model = AppModel(overlay: overlay)
        self.panel = panel
        self.overlay = overlay
        self.model = model
        model.onNavigationRecovery = { [weak self] record in self?.showNavigationRecovery(record) }
        model.onNavigationRecoveryDismissal = { [weak self] in self?.recoveryWindow?.orderOut(nil) }
        panel.contentView = NSHostingView(rootView: OverlayCard(model: model,
            onSettings: { [weak self] in self?.showSettings() },
            onSession: { [weak model] record in model?.navigate(record) }))
        menu = MenuBarController(overlay: overlay,
            onSettings: { [weak self] in self?.showSettings() },
            onDiagnostics: { [weak self] in self?.showDiagnostics() },
            onQuit: { NSApplication.shared.terminate(nil) })
        overlay.show()
        model.start()
        if ProcessInfo.processInfo.environment["CI"] == "true",
           CommandLine.arguments.contains("--capture-companions") {
            showPreferences(.companions)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.overlay.persistPlacement()
        model?.stop()
    }

    private func showNavigationRecovery(_ record: SessionRecord) {
        guard let model else { return }
        if recoveryWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Claude session recovery"
            window.isReleasedWhenClosed = false
            window.center(); recoveryWindow = window
        }
        recoveryWindow?.contentView = NSHostingView(rootView: NavigationRecoveryView(model: model, record: record))
        NSApplication.shared.activate(ignoringOtherApps: true)
        recoveryWindow?.makeKeyAndOrderFront(nil)
    }

    private func showSettings() { showPreferences(.settings) }
    private func showDiagnostics() { showPreferences(.diagnostics) }

    private func showPreferences(_ tab: AppModel.PreferencesTab) {
        guard let model else { return }
        model.preferencesTab = tab
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 610),
                styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "\(ProductIdentity.appName) Settings & Diagnostics"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: PreferencesRootView(model: model))
            window.center()
            settingsWindow = window
        }
        model.loginItem.refresh()
        NSApplication.shared.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { PulseDeckDelegate() } // Retain NSApplication's weak delegate at top level.
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
