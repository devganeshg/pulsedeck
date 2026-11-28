import CoreGraphics

public struct WindowPlacement: Codable, Equatable, Sendable {
    public var frame: CGRect
    public var screenIdentifier: String?

    public init(frame: CGRect, screenIdentifier: String? = nil) {
        self.frame = frame
        self.screenIdentifier = screenIdentifier
    }

    /// Uses visible frames in the same coordinate system as the saved window.
    /// A fully offscreen window returns to primary; partial windows use their
    /// largest screen intersection. Full containment keeps the title reachable.
    public static func clamp(_ frame: CGRect, to visibleFrames: [CGRect], primaryFrame: CGRect) -> CGRect {
        let screens = visibleFrames.filter(isUsable)
        guard let fallback = isUsable(primaryFrame) ? primaryFrame : screens.first else { return .zero }

        var target = fallback
        if isUsable(frame) {
            var largestArea: CGFloat = 0
            for screen in screens {
                let intersection = frame.intersection(screen)
                let area = intersection.isNull ? 0 : intersection.width * intersection.height
                if area > largestArea {
                    largestArea = area
                    target = screen
                }
            }
        }

        let width = frame.size.width.isFinite && frame.size.width > 0 ? min(frame.size.width, target.width) : target.width
        let height = frame.size.height.isFinite && frame.size.height > 0 ? min(frame.size.height, target.height) : target.height
        let x = frame.origin.x.isFinite ? frame.origin.x : target.minX
        let y = frame.origin.y.isFinite ? frame.origin.y : target.maxY - height
        return CGRect(
            x: min(max(x, target.minX), target.maxX - width),
            y: min(max(y, target.minY), target.maxY - height),
            width: width,
            height: height
        )
    }

    private static func isUsable(_ frame: CGRect) -> Bool {
        frame.origin.x.isFinite && frame.origin.y.isFinite &&
        frame.size.width.isFinite && frame.size.height.isFinite &&
        frame.size.width > 0 && frame.size.height > 0 &&
        frame.maxX.isFinite && frame.maxY.isFinite
    }
}
