import AppKit
import PulseDeckCore

public struct OverlayScreen {
    public let identifier: String
    public let visibleFrame: CGRect

    public init(identifier: String, visibleFrame: CGRect) {
        self.identifier = identifier
        self.visibleFrame = visibleFrame
    }

    public static func connected() -> [OverlayScreen] {
        NSScreen.screens.map { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let uuid = number.flatMap { CGDisplayCreateUUIDFromDisplayID($0.uint32Value)?.takeRetainedValue() }
            let identifier = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? "unknown-display"
            return OverlayScreen(identifier: identifier, visibleFrame: screen.visibleFrame)
        }
    }
}

/// UI-thread owned. The injected window and screen list keep geometry tests desktop-free.
public final class OverlayController {
    public static let preferencesDomain = "local.pulsedeck.preferences"
    public private(set) var preferences: Preferences
    public var onPreferencesChanged: ((Preferences) -> Void)?
    private let panel: OverlayPanelState
    private let defaults: UserDefaults
    private let screens: () -> [OverlayScreen]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var dragOrigin: CGRect?
    private let preferencesKey = "preferences.v1"
    private let placementKey = "placement.v1"

    public init(panel: OverlayPanelState,
                defaults: UserDefaults = UserDefaults(suiteName: OverlayController.preferencesDomain)!,
                screens: @escaping () -> [OverlayScreen] = OverlayScreen.connected,
                observeScreenChanges: Bool = true) {
        self.panel = panel
        self.defaults = defaults
        self.screens = screens
        preferences = defaults.data(forKey: preferencesKey).flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
        panel.onTitleDoubleClick = { [weak self] in self?.toggleCompact() }
        applyWindowMode()
        restorePlacement()
        if observeScreenChanges {
            observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.screenParametersChanged() }
            observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification) { $0.screenParametersChanged() }
            if let window = panel as? NSWindow {
                observe(.default, NSWindow.didMoveNotification, object: window) { $0.persistPlacement() }
                observe(.default, NSWindow.didChangeScreenNotification, object: window) { $0.persistPlacement() }
            }
        }
    }

    deinit { for (center, token) in observers { center.removeObserver(token) } }

    public func applyPreferences(_ value: Preferences) {
        preferences = value
        applyWindowMode()
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: preferencesKey) }
        onPreferencesChanged?(value)
    }

    public func setClickThrough(_ enabled: Bool) {
        var value = preferences
        value.clickThrough = enabled
        applyPreferences(value)
    }

    public func toggleClickThrough() { setClickThrough(!preferences.clickThrough) }
    public func toggleCompact() {
        var value = preferences
        value.compact.toggle()
        applyPreferences(value)
    }
    public func toggleVisibility() { panel.isVisible ? panel.hideOverlay() : panel.showOverlay() }
    public func show() { panel.showOverlay() }

    public func beginDrag() { dragOrigin = panel.frame }

    public func updateDrag(translation: CGSize) {
        guard translation.width.isFinite, translation.height.isFinite else { return }
        if dragOrigin == nil { dragOrigin = panel.frame }
        guard let origin = dragOrigin else { return }
        let moved = origin.offsetBy(dx: translation.width, dy: -translation.height)
        panel.setFrame(clamped(moved), display: true)
    }

    public func endDrag() {
        guard dragOrigin != nil else { return }
        dragOrigin = nil
        persistPlacement()
    }

    public func fitContent(_ size: CGSize) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        let old = panel.frame
        let target = screens().max { area(old.intersection($0.visibleFrame)) < area(old.intersection($1.visibleFrame)) }
        let next = CGRect(x: old.minX, y: old.maxY - size.height, width: size.width, height: size.height)
        if let target, area(old.intersection(target.visibleFrame)) > 0 {
            panel.setFrame(WindowPlacement.clamp(next, to: [target.visibleFrame], primaryFrame: target.visibleFrame), display: true)
        } else {
            panel.setFrame(clamped(next), display: true)
        }
        persistPlacement()
    }

    public func restorePlacement() {
        let displays = screens()
        guard let primary = displays.first else { return }
        var frame: CGRect
        if let data = defaults.data(forKey: placementKey),
           let saved = try? JSONDecoder().decode(WindowPlacement.self, from: data) {
            // Stored origin is relative to the owning display's visible frame.
            let target = displays.first { $0.identifier == saved.screenIdentifier } ?? primary
            frame = saved.frame.offsetBy(dx: target.visibleFrame.minX, dy: target.visibleFrame.minY)
            frame = WindowPlacement.clamp(frame, to: [target.visibleFrame], primaryFrame: target.visibleFrame)
        } else {
            frame = panel.frame
            frame.origin = CGPoint(x: primary.visibleFrame.maxX - frame.width - 24,
                                   y: primary.visibleFrame.maxY - frame.height - 24)
        }
        panel.setFrame(clamped(frame), display: true)
    }

    public func screenParametersChanged() {
        panel.setFrame(clamped(panel.frame), display: true)
        persistPlacement()
    }

    public func persistPlacement() {
        let frame = panel.frame
        let target = screens().max { area(frame.intersection($0.visibleFrame)) < area(frame.intersection($1.visibleFrame)) }
        guard let target else { return }
        let relative = frame.offsetBy(dx: -target.visibleFrame.minX, dy: -target.visibleFrame.minY)
        let value = WindowPlacement(frame: relative, screenIdentifier: target.identifier)
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: placementKey) }
    }

    private func applyWindowMode() {
        panel.ignoresMouseEvents = preferences.clickThrough
        panel.alphaValue = CGFloat(preferences.clickThrough ? preferences.clickThroughOpacity : preferences.interactiveOpacity)
    }

    private func clamped(_ frame: CGRect) -> CGRect {
        let frames = screens().map(\.visibleFrame)
        guard let primary = frames.first else { return frame }
        return WindowPlacement.clamp(frame, to: frames, primaryFrame: primary)
    }

    private func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, object: AnyObject? = nil,
                         action: @escaping (OverlayController) -> Void) {
        let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            if let self { action(self) }
        }
        observers.append((center, token))
    }
}
