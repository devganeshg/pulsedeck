import Foundation
import AppKit
import ImageIO
import CoreGraphics
import PulseDeckCore
@testable import PulseDeckMac

func testOverlayPreferencesDomainDiffersFromBundleIdentity() throws {
    try expect(OverlayController.preferencesDomain != ProductIdentity.bundleIdentifier,
               "NSUserDefaults suite names must not reuse the running app bundle identifier")
}

func testOverlayTitleIntrinsicSizeFitsApprovedIdentity() throws {
    let title = TitleDragView()
    let textSize = (ProductIdentity.appName as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
    try expect(title.intrinsicContentSize == NSSize(width: ceil(22 + 8 + textSize.width), height: 24),
               "identity width must fit a 22pt photo, 8pt gap and natively measured PulseDeck title")
}

func testOverlayTitleGeometryStaysInsideMeasuredBounds() throws {
    for scale: CGFloat in [1, 2] {
        let layout = TitleIdentityLayout(scale: scale)
        let bounds = CGRect(origin: .zero, size: layout.size)
        try expect(layout.avatarRect.size == CGSize(width: 22, height: 22), "approved photo diameter is 22pt")
        try expect(layout.titleRect.minX - layout.avatarRect.maxX == 8, "photo/title gap is 8pt")
        try expect(bounds.contains(layout.avatarRect) && bounds.contains(layout.titleRect), "photo and text must fit without clipping")
        let measured = (ProductIdentity.appName as NSString).size(withAttributes: [.font: TitleIdentityLayout.font])
        try expect(layout.titleRect.width >= measured.width && layout.titleRect.height >= measured.height,
                   "native font measurement must fit the title including its line height")
        for rect in [layout.avatarRect, layout.titleRect] {
            for edge in [rect.minX, rect.minY, rect.maxX, rect.maxY] {
                try expect(abs(edge * scale - (edge * scale).rounded()) < 0.0001, "identity edges must align to backing pixels")
            }
        }
        let title = TitleDragView()
        try expect(title.intrinsicContentSize == layout.size, "AppKit and SwiftUI must share one content size")
    }
}

func testOverlayTitleLoadsCopiedAvatarFromRuntimeBundle() throws {
    guard let url = TitleDragView.avatarURL else { throw TestFailure(description: "Missing Bundle.module avatar") }
    let expectedPrefix = Bundle.module.bundleURL.resolvingSymlinksInPath().path + "/"
    try expect(url.lastPathComponent == "PulseDeckAvatar.png" && url.resolvingSymlinksInPath().path.hasPrefix(expectedPrefix),
               "resource must load from inside the compiled SwiftPM bundle, not a workspace fallback")
    if Bundle.main.bundleURL.pathExtension == "app" {
        try expect(url.path.hasPrefix(Bundle.main.resourceURL?.resolvingSymlinksInPath().path ?? ""),
                   "packaged runtime must select Contents/Resources, never the build-directory fallback: \(url.path)")
    }
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)
    let image = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    try expect(image?.width == 1024 && image?.height == 1024 && TitleDragView.avatar != nil,
               "copied 1024px PNG must decode at runtime")
}

func testOverlayTitleRendersCircularPhotoAndBoundedTextHeadlessly() throws {
    let title = TitleDragView()
    title.setFrameSize(title.intrinsicContentSize)
    let width = Int(title.bounds.width), height = Int(title.bounds.height)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.clear(title.bounds)
    title.draw(title.bounds)
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    try expect(bitmap.colorAt(x: 11, y: 12)!.alphaComponent > 0.9, "photo center must render")
    for (x, y) in [(0, 1), (21, 1), (0, 22), (21, 22)] {
        try expect(bitmap.colorAt(x: x, y: y)!.alphaComponent == 0, "photo corners must be circularly clipped")
    }
    for x in 22..<30 {
        try expect((0..<height).allSatisfy { bitmap.colorAt(x: x, y: $0)!.alphaComponent == 0 }, "8pt identity gap must remain clear")
    }
    try expect((30..<width).contains { x in (0..<height).contains { bitmap.colorAt(x: x, y: $0)!.alphaComponent > 0 } },
               "PulseDeck text must render within measured bounds")
    if let path = ProcessInfo.processInfo.environment["PULSEDECK_TITLE_PREVIEW"] {
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}

private final class RecordingOverlayPanel: OverlayPanelState {
    var alphaValue: CGFloat = 1
    var ignoresMouseEvents = false
    var frame = CGRect(x: 100, y: 200, width: 320, height: 360)
    var isVisible = false
    var onTitleDoubleClick: (() -> Void)?
    func setFrame(_ frame: CGRect, display: Bool) { self.frame = frame }
    func showOverlay() { isVisible = true }
    func hideOverlay() { isVisible = false }
}

private let primaryOverlayScreen = OverlayScreen(identifier: "primary", visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))

private func withOverlay(_ body: (RecordingOverlayPanel, OverlayController, UserDefaults) throws -> Void) throws {
    let domain = "PulseDeckTests.overlay.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let panel = RecordingOverlayPanel()
    let controller = OverlayController(panel: panel, defaults: defaults, screens: { [primaryOverlayScreen] }, observeScreenChanges: false)
    try body(panel, controller, defaults)
}

func testOverlaySettingsPersistAndApplyBothModesImmediately() throws {
    try withOverlay { panel, controller, defaults in
        var updates: [Preferences] = []
        controller.onPreferencesChanged = { updates.append($0) }
        var settings = controller.preferences
        settings.interactiveOpacity = 0.63
        settings.clickThroughOpacity = 0.27
        settings.refreshInterval = 1
        settings.shortcut = Shortcut(keyCode: 12, command: true, shift: false, option: true)
        controller.applyPreferences(settings)
        try expect(panel.alphaValue == 0.63 && !panel.ignoresMouseEvents, "interactive slider immediately applies without toggling")
        controller.setClickThrough(true)
        settings = controller.preferences
        settings.clickThroughOpacity = 0.19
        settings.refreshInterval = 5
        settings.compact = true
        controller.applyPreferences(settings)
        try expect(panel.alphaValue == 0.19 && panel.ignoresMouseEvents, "click-through slider immediately applies without toggling")
        let restored = OverlayController(panel: RecordingOverlayPanel(), defaults: defaults, screens: { [primaryOverlayScreen] }, observeScreenChanges: false)
        try expect(restored.preferences == settings && !settings.notificationsEnabled, "all settings persist; notifications remain opt-in")
        try expect(updates.last == settings && updates.first?.refreshInterval == 1, "settings notify sampler/UI with each actual interval")
    }
}

func testOverlayClickThroughUsesIndependentOpacity() throws {
    try withOverlay { panel, controller, _ in
        try expect(!panel.ignoresMouseEvents && panel.alphaValue == 0.9, "interactive defaults applied immediately")
        controller.toggleClickThrough()
        try expect(panel.ignoresMouseEvents && panel.alphaValue == 0.35, "click-through uses its own opacity")
        controller.setClickThrough(false)
        try expect(!panel.ignoresMouseEvents && panel.alphaValue == 0.9, "interactive mode recovers mouse input")
    }
}

func testOverlayPreferencesApplyWithoutTogglingMode() throws {
    try withOverlay { panel, controller, defaults in
        var preferences = controller.preferences
        preferences.interactiveOpacity = 0.72
        preferences.clickThroughOpacity = 0.22
        controller.applyPreferences(preferences)
        try expect(!panel.ignoresMouseEvents && panel.alphaValue == 0.72, "opacity changes must not toggle mode")
        controller.setClickThrough(true)
        try expect(panel.alphaValue == 0.22, "new click-through opacity is used")
        let second = OverlayController(panel: RecordingOverlayPanel(), defaults: defaults, screens: { [primaryOverlayScreen] }, observeScreenChanges: false)
        try expect(second.preferences.clickThrough && second.preferences.interactiveOpacity == 0.72, "preferences persist in injected domain")
    }
}

func testOverlayDoubleClickWiresCompactAndPersists() throws {
    try withOverlay { panel, controller, defaults in
        var observed: Preferences?
        controller.onPreferencesChanged = { observed = $0 }
        try expect(!controller.preferences.compact, "card is the default")
        try expect(panel.onTitleDoubleClick != nil, "title double click must be connected")
        panel.onTitleDoubleClick?()
        try expect(controller.preferences.compact && observed?.compact == true, "double click toggles model and notifies UI")
        let second = OverlayController(panel: RecordingOverlayPanel(), defaults: defaults, screens: { [primaryOverlayScreen] }, observeScreenChanges: false)
        try expect(second.preferences.compact, "compact state is restored")
        controller.toggleCompact()
        try expect(!controller.preferences.compact, "compact toggles back")
    }
}

func testOverlayVisibilityRecoversClickThrough() throws {
    try withOverlay { panel, controller, _ in
        controller.setClickThrough(true)
        controller.toggleVisibility()
        try expect(panel.isVisible, "menu can show click-through panel")
        controller.toggleVisibility()
        try expect(!panel.isVisible, "menu can hide click-through panel")
        try expect(panel.ignoresMouseEvents, "visibility does not silently change mode")
    }
}

func testOverlayContinuousDragMovesClampsAndPersists() throws {
    try withOverlay { panel, controller, defaults in
        panel.frame = CGRect(x: 100, y: 250, width: 320, height: 80)
        controller.beginDrag()
        controller.updateDrag(translation: CGSize(width: 90, height: 40))
        try expect(panel.frame == CGRect(x: 190, y: 210, width: 320, height: 80), "drag uses rightward x and upward screen y coordinates")
        controller.updateDrag(translation: CGSize(width: 2000, height: -2000))
        try expect(primaryOverlayScreen.visibleFrame.contains(panel.frame), "continuous drag remains inside the visible display")
        controller.endDrag()
        let data = defaults.data(forKey: "placement.v1")
        try expect(data != nil, "ending drag persists the final placement")
    }
}

func testOverlayFitsContentAnchoredAtTop() throws {
    try withOverlay { panel, controller, _ in
        panel.frame = CGRect(x: 100, y: 250, width: 320, height: 350)
        controller.fitContent(CGSize(width: 320, height: 48))
        try expect(panel.frame == CGRect(x: 100, y: 552, width: 320, height: 48), "compact resize retains top edge")
        controller.fitContent(CGSize(width: 320, height: 450))
        try expect(panel.frame.maxY == 600 && panel.frame.height == 450, "expansion retains top edge")
        controller.fitContent(CGSize(width: CGFloat.nan, height: -1))
        try expect(panel.frame.height == 450, "invalid layout does not corrupt frame")
    }
}

func testOverlayExpansionStaysOnCurrentVerticalDisplay() throws {
    try withOverlay { panel, _, defaults in
        let upper = OverlayScreen(identifier: "upper", visibleFrame: CGRect(x: 0, y: 900, width: 1440, height: 900))
        let controller = OverlayController(panel: panel, defaults: defaults, screens: { [primaryOverlayScreen, upper] }, observeScreenChanges: false)
        panel.frame = CGRect(x: 100, y: 920, width: 320, height: 48)
        controller.persistPlacement()
        controller.fitContent(CGSize(width: 320, height: 450))
        try expect(panel.frame == CGRect(x: 100, y: 900, width: 320, height: 450), "expanding a capsule near the upper display's bottom must stay on that display")
    }
}

func testOverlayPlacementUsesDisplayUUIDAndRelativeOrigin() throws {
    try withOverlay { panel, controller, defaults in
        let left = OverlayScreen(identifier: "left-display", visibleFrame: CGRect(x: -1600, y: 40, width: 1600, height: 960))
        let moved = OverlayController(panel: panel, defaults: defaults, screens: { [primaryOverlayScreen, left] }, observeScreenChanges: false)
        panel.frame = CGRect(x: -1500, y: 200, width: 320, height: 360)
        moved.persistPlacement()
        let shifted = OverlayScreen(identifier: "left-display", visibleFrame: CGRect(x: -1700, y: 100, width: 1600, height: 960))
        let restored = RecordingOverlayPanel()
        _ = OverlayController(panel: restored, defaults: defaults, screens: { [primaryOverlayScreen, shifted] }, observeScreenChanges: false)
        try expect(restored.frame == CGRect(x: -1600, y: 260, width: 320, height: 360), "same UUID restores visible-frame-relative offset and negative coordinates")
        controller.restorePlacement()
        try expect(primaryOverlayScreen.visibleFrame.contains(panel.frame), "disconnected display restores to primary")
    }
}

func testOverlayScreenChangesClampAndHeightStaysReachable() throws {
    try withOverlay { panel, controller, _ in
        panel.frame = CGRect(x: 1420, y: -50, width: 320, height: 360)
        controller.screenParametersChanged()
        try expect(primaryOverlayScreen.visibleFrame.contains(panel.frame), "screen observer entry point clamps whole panel")
        controller.fitContent(CGSize(width: 320, height: 2000))
        try expect(panel.frame.height == 900 && panel.frame.minY == 0, "oversized content keeps title reachable")
    }
}

func testOverlayDisconnectedUUIDChoosesPrimaryNotAnotherDisplay() throws {
    try withOverlay { panel, _, defaults in
        let wide = OverlayScreen(identifier: "old-wide", visibleFrame: CGRect(x: 0, y: 0, width: 4000, height: 1000))
        let controller = OverlayController(panel: panel, defaults: defaults, screens: { [wide] }, observeScreenChanges: false)
        panel.frame = CGRect(x: 1800, y: 200, width: 320, height: 360)
        controller.persistPlacement()
        let right = OverlayScreen(identifier: "unrelated-right", visibleFrame: CGRect(x: 1440, y: 0, width: 1440, height: 900))
        let restored = RecordingOverlayPanel()
        _ = OverlayController(panel: restored, defaults: defaults, screens: { [primaryOverlayScreen, right] }, observeScreenChanges: false)
        try expect(primaryOverlayScreen.visibleFrame.contains(restored.frame), "a missing saved display must select primary, even when its old offset intersects another connected display")
    }
}

func testOverlayTitleCallbackDoesNotRetainController() throws {
    let panel = RecordingOverlayPanel()
    let domain = "PulseDeckTests.overlay.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    weak var released: OverlayController?
    do {
        let controller = OverlayController(panel: panel, defaults: defaults, screens: { [primaryOverlayScreen] }, observeScreenChanges: false)
        released = controller
    }
    try expect(released == nil, "panel callback must not create controller retention cycle")
    panel.onTitleDoubleClick?()
}
