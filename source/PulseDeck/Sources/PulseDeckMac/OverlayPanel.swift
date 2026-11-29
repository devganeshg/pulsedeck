import AppKit
import SwiftUI
import PulseDeckCore

/// The small window surface used by the controller; tests never create NSApplication.
public protocol OverlayPanelState: AnyObject {
    var alphaValue: CGFloat { get set }
    var ignoresMouseEvents: Bool { get set }
    var frame: CGRect { get }
    var isVisible: Bool { get }
    var onTitleDoubleClick: (() -> Void)? { get set }
    func setFrame(_ frame: CGRect, display: Bool)
    func showOverlay()
    func hideOverlay()
}

public final class OverlayPanel: NSPanel, OverlayPanelState {
    public var onTitleDoubleClick: (() -> Void)?

    public init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 320, height: 360),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        becomesKeyOnlyIfNeeded = true
        title = ProductIdentity.appName
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
    public func showOverlay() { orderFrontRegardless() }
    public func hideOverlay() { orderOut(nil) }
}

/// Place only in the title's own layout region, never over buttons or metric rows.
public struct OverlayTitleHandle: NSViewRepresentable {
    public init() {}
    public func makeNSView(context: Context) -> NSView { TitleDragView() }
    public func updateNSView(_ nsView: NSView, context: Context) {}
    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

/// One measured identity size for both SwiftUI layouts and native drawing.
struct TitleIdentityLayout {
    static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    let size: CGSize
    let avatarRect: CGRect
    let titleRect: CGRect

    init(scale: CGFloat = 1) {
        let text = (ProductIdentity.appName as NSString).size(withAttributes: [.font: Self.font])
        size = CGSize(width: ceil(22 + 8 + text.width), height: 24)
        avatarRect = CGRect(x: 0, y: 1, width: 22, height: 22)
        let height = ceil(text.height * scale) / scale
        titleRect = CGRect(x: 30, y: floor((24 - height) / 2 * scale) / scale,
                           width: size.width - 30, height: height)
    }
}

final class TitleDragView: NSView {
    static let avatarURL: URL? = {
        // Swift 5.10's generated Bundle.module accessor does not search an app's
        // Contents/Resources. Never let a packaged app fall back to a build path.
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.resourceURL
                .flatMap { Bundle(url: $0.appendingPathComponent("PulseDeck_PulseDeckMac.bundle")) }?
                .url(forResource: "PulseDeckAvatar", withExtension: "png")
        }
        return Bundle.module.url(forResource: "PulseDeckAvatar", withExtension: "png")
    }()
    static let avatar = avatarURL.flatMap { NSImage(contentsOf: $0) }

    /// The user's chosen picture when present, otherwise the bundled PulseDeck logo.
    static func picture(from store: OverlayPictureStore) -> NSImage? {
        store.image() ?? avatar
    }

    private let pictureStore: OverlayPictureStore
    private var picture: NSImage?
    private var pictureObserver: NSObjectProtocol?

    init(pictureStore: OverlayPictureStore = .shared) {
        self.pictureStore = pictureStore
        picture = Self.picture(from: pictureStore)
        super.init(frame: .zero)
        pictureObserver = NotificationCenter.default.addObserver(
            forName: OverlayPictureStore.didChange, object: pictureStore, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.picture = Self.picture(from: self.pictureStore)
            self.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        if let pictureObserver { NotificationCenter.default.removeObserver(pictureObserver) }
    }

    override var intrinsicContentSize: NSSize { TitleIdentityLayout().size }
    override func draw(_ dirtyRect: NSRect) {
        let layout = TitleIdentityLayout(scale: window?.backingScaleFactor ?? 1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(ovalIn: layout.avatarRect).addClip()
        picture?.draw(in: layout.avatarRect)
        NSGraphicsContext.restoreGraphicsState()
        (ProductIdentity.appName as NSString).draw(in: layout.titleRect,
            withAttributes: [.font: TitleIdentityLayout.font, .foregroundColor: NSColor.white])
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            (window as? OverlayPanel)?.onTitleDoubleClick?()
        } else if event.clickCount == 1 {
            window?.performDrag(with: event)
        }
    }
    override func accessibilityLabel() -> String? { "\(ProductIdentity.appName) title. Drag to move; double-click to toggle compact view." }
}
