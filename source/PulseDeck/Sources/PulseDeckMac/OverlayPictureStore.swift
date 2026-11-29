import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The user's optional overlay picture. A chosen image is validated, center-cropped, scaled to a small
/// square PNG, and stored privately in PulseDeck's support directory; the original file is never retained.
public final class OverlayPictureStore {
    public enum Failure: LocalizedError, Equatable {
        case tooLarge, unreadableImage

        public var errorDescription: String? {
            switch self {
            case .tooLarge: return "That file is larger than 20 MB. Choose a smaller image."
            case .unreadableImage: return "That file is not a supported image."
            }
        }
    }

    public static let didChange = Notification.Name("PulseDeckOverlayPictureDidChange")
    public static let maximumSourceBytes = 20 * 1_048_576
    public static let pixelSize = 256
    public static let shared = OverlayPictureStore()

    public let directory: URL
    public var pictureURL: URL { directory.appendingPathComponent("overlay-picture.png") }
    public var isCustom: Bool { FileManager.default.fileExists(atPath: pictureURL.path) }

    public init(directory: URL = SessionStore.defaultDirectory) {
        self.directory = directory
    }

    public func image() -> NSImage? {
        isCustom ? NSImage(contentsOf: pictureURL) : nil
    }

    public func setPicture(from source: URL) throws {
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= Self.maximumSourceBytes else { throw Failure.tooLarge }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,  // honor camera orientation
            kCGImageSourceThumbnailMaxPixelSize: 1024,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              CGImageSourceGetCount(imageSource) > 0,
              let decoded = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary),
              decoded.width > 0, decoded.height > 0 else { throw Failure.unreadableImage }

        let side = min(decoded.width, decoded.height)
        let crop = CGRect(x: (decoded.width - side) / 2, y: (decoded.height - side) / 2, width: side, height: side)
        let pixels = Self.pixelSize
        guard let square = decoded.cropping(to: crop),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.unreadableImage }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let scaled = context.makeImage() else { throw Failure.unreadableImage }

        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure.unreadableImage
        }
        CGImageDestinationAddImage(destination, scaled, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.unreadableImage }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Atomic replacement never follows a link planted at the destination name.
        try (png as Data).write(to: pictureURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pictureURL.path)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    public func reset() throws {
        if isCustom { try FileManager.default.removeItem(at: pictureURL) }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// What the overlay title shows now: the chosen picture, or the bundled PulseDeck logo.
    public func currentImage() -> NSImage? {
        TitleDragView.picture(from: self)
    }
}
