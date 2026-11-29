import Foundation
import AppKit
import ImageIO
@testable import PulseDeckMac

private func pictureDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulsedeck-picture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writePNG(width: Int, height: Int, to url: URL) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.systemTeal.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

private func pixelSize(_ url: URL) -> (Int, Int)? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return (image.width, image.height)
}

func testOverlayPictureNormalizesToPrivateSquarePNG() throws {
    let directory = try pictureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = OverlayPictureStore(directory: directory.appendingPathComponent("support"))
    try expect(!store.isCustom && store.image() == nil, "a fresh store uses the bundled logo")
    let source = directory.appendingPathComponent("wide.png")
    try writePNG(width: 400, height: 200, to: source)
    try store.setPicture(from: source)
    try expect(store.isCustom && store.image() != nil, "a chosen picture becomes the overlay picture")
    let size = pixelSize(store.pictureURL)
    try expect(size?.0 == OverlayPictureStore.pixelSize && size?.1 == OverlayPictureStore.pixelSize,
               "picture is center-cropped and scaled to a square PNG")
    let mode = try FileManager.default.attributesOfItem(atPath: store.pictureURL.path)[.posixPermissions] as? Int
    try expect(mode == 0o600, "stored picture is private to the user")
    try expect(FileManager.default.fileExists(atPath: source.path), "the original file is never moved or modified")
}

func testOverlayPictureRejectsNonImageAndKeepsPrevious() throws {
    let directory = try pictureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = OverlayPictureStore(directory: directory)
    let good = directory.appendingPathComponent("good.png")
    try writePNG(width: 64, height: 64, to: good)
    try store.setPicture(from: good)
    let before = try Data(contentsOf: store.pictureURL)
    let text = directory.appendingPathComponent("notes.png")
    try Data("not an image".utf8).write(to: text)
    do {
        try store.setPicture(from: text)
        throw TestFailure(description: "non-image accepted")
    } catch OverlayPictureStore.Failure.unreadableImage {}
    let after = try Data(contentsOf: store.pictureURL)
    try expect(after == before, "a rejected picture keeps the previous one")
}

func testOverlayPictureRejectsOversizedFile() throws {
    let directory = try pictureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = OverlayPictureStore(directory: directory)
    let huge = directory.appendingPathComponent("huge.png")
    FileManager.default.createFile(atPath: huge.path, contents: nil)
    let handle = try FileHandle(forWritingTo: huge)
    try handle.truncate(atOffset: UInt64(OverlayPictureStore.maximumSourceBytes + 1))
    try handle.close()
    do {
        try store.setPicture(from: huge)
        throw TestFailure(description: "oversized file accepted")
    } catch OverlayPictureStore.Failure.tooLarge {}
    try expect(!store.isCustom, "nothing is stored for a rejected file")
}

func testOverlayPictureResetReturnsToLogoAndNotifies() throws {
    let directory = try pictureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = OverlayPictureStore(directory: directory)
    var notifications = 0
    let token = NotificationCenter.default.addObserver(forName: OverlayPictureStore.didChange, object: store, queue: nil) { _ in
        notifications += 1
    }
    defer { NotificationCenter.default.removeObserver(token) }
    let source = directory.appendingPathComponent("square.png")
    try writePNG(width: 32, height: 32, to: source)
    try store.setPicture(from: source)
    try store.reset()
    try expect(!store.isCustom && !FileManager.default.fileExists(atPath: store.pictureURL.path), "reset removes the custom picture")
    try store.reset()
    try expect(notifications == 3, "set and each reset notify the overlay to redraw")
}

func testOverlayTitleUsesCustomPictureThenLogo() throws {
    let directory = try pictureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = OverlayPictureStore(directory: directory)
    try expect(TitleDragView.picture(from: store) === TitleDragView.avatar, "the bundled logo is the default picture")
    let source = directory.appendingPathComponent("me.png")
    try writePNG(width: 120, height: 90, to: source)
    try store.setPicture(from: source)
    let custom = TitleDragView.picture(from: store)
    try expect(custom != nil && custom !== TitleDragView.avatar, "a custom picture replaces the logo")
    try store.reset()
    try expect(TitleDragView.picture(from: store) === TitleDragView.avatar, "reset restores the logo")
}
