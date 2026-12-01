import AppKit
import SwiftUI
import PulseDeckCore

@MainActor
struct OriginalCompanionArtwork: View {
    let pet: CompanionPet
    let pose: CompanionAnimation.Pose
    let alternate: Bool
    let blinking: Bool

    var body: some View {
        Image(nsImage: CompanionSpriteCache.image(pet: pet, pose: pose, alternate: alternate, blinking: blinking))
            .resizable()
            .interpolation(.high)
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .rotationEffect(.degrees(pet == .penguin && pose == .walking ? (alternate ? -4 : 4) : 0))
    }
}

@MainActor
private enum CompanionSpriteCache {
    static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    static func image(pet: CompanionPet, pose: CompanionAnimation.Pose, alternate: Bool, blinking: Bool) -> NSImage {
        let key = "\(pet.rawValue)-\(pose.rawValue)-\(alternate)-\(blinking)" as NSString
        if let cached = images.object(forKey: key) { return cached }
        let image = NSImage(size: NSSize(width: 128, height: 96))
        image.lockFocus()
        if let context = NSGraphicsContext.current?.cgContext {
            context.translateBy(x: 0, y: 96)
            context.scaleBy(x: 4, y: -4)
            draw(pet: pet, pose: pose, alternate: alternate, blinking: blinking, in: context)
        }
        image.unlockFocus()
        image.size = NSSize(width: 32, height: 24)
        images.setObject(image, forKey: key)
        return image
    }

    private static func draw(pet: CompanionPet, pose: CompanionAnimation.Pose, alternate: Bool,
                             blinking: Bool, in context: CGContext) {
        let ink = NSColor(calibratedRed: 0.10, green: 0.16, blue: 0.20, alpha: 1)
        let teal = NSColor(calibratedRed: 0.20, green: 0.76, blue: 0.78, alpha: 1)
        let coral = NSColor(calibratedRed: 1, green: 0.46, blue: 0.47, alpha: 1)
        let yellow = NSColor(calibratedRed: 1, green: 0.75, blue: 0.22, alpha: 1)
        let sleeping = pose == .sleeping
        let greeting = pose == .greeting
        func ellipse(_ rect: CGRect, _ color: NSColor) {
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: rect)
        }
        func box(_ rect: CGRect, _ radius: CGFloat, _ color: NSColor) {
            context.setFillColor(color.cgColor)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        func line(_ start: CGPoint, _ end: CGPoint, _ color: NSColor, _ width: CGFloat = 1) {
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(width)
            context.setLineCap(.round)
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
        }
        func eyes(at origin: CGPoint, color: NSColor) {
            for offset: CGFloat in [0, 6] {
                if sleeping || blinking {
                    line(CGPoint(x: origin.x + offset, y: origin.y + 1), CGPoint(x: origin.x + offset + 2, y: origin.y + 1), color)
                } else {
                    ellipse(CGRect(x: origin.x + offset, y: origin.y, width: 2, height: greeting ? 3 : 2.5), color)
                }
            }
        }

        switch pet {
        case .robot:
            let bodyY: CGFloat = sleeping ? 10 : 6
            ellipse(CGRect(x: 7, y: 18, width: 7, height: 5), ink)
            ellipse(CGRect(x: 19, y: 18, width: 7, height: 5), ink)
            line(CGPoint(x: 10, y: 20), CGPoint(x: alternate ? 12 : 9, y: 21), teal)
            line(CGPoint(x: 22, y: 20), CGPoint(x: alternate ? 24 : 21, y: 21), teal)
            box(CGRect(x: 7, y: bodyY, width: 19, height: sleeping ? 10 : 14), 3, teal)
            box(CGRect(x: 9, y: bodyY + 2, width: 15, height: 7), 2, ink)
            eyes(at: CGPoint(x: pose == .looking && alternate ? 12 : 11, y: bodyY + 4), color: sleeping ? .gray : .green)
            line(CGPoint(x: 16, y: bodyY), CGPoint(x: 16, y: pose == .stretching ? 1 : 3), ink, 1.5)
            ellipse(CGRect(x: 14.5, y: pose == .stretching ? 0 : 1.5, width: 3, height: 3), greeting ? yellow : coral)
            box(CGRect(x: 12, y: 16, width: 8, height: 2), 1, ink)
            box(CGRect(x: 13, y: 16.5, width: sleeping ? 6 : 5, height: 1), 0.5, .green)
            let handY: CGFloat = greeting ? (alternate ? 4 : 7) : (pose == .grooming ? 11 : 16)
            line(CGPoint(x: 25, y: 12), CGPoint(x: 29, y: handY), teal, 2)
            ellipse(CGRect(x: 27, y: handY - 1, width: 4, height: 3), yellow)
            line(CGPoint(x: 7, y: 12), CGPoint(x: 3, y: 16), teal, 2)
        case .penguin:
            let bodyY: CGFloat = sleeping ? 9 : 3
            ellipse(CGRect(x: 8, y: 20, width: 7, height: 3), yellow)
            ellipse(CGRect(x: 18, y: pose == .walking && alternate ? 19 : 21, width: 7, height: 2), yellow)
            ellipse(CGRect(x: 8, y: bodyY, width: 17, height: 23 - bodyY), ink)
            ellipse(CGRect(x: 11, y: bodyY + 4, width: 12, height: 18 - bodyY), .white)
            ellipse(CGRect(x: 10, y: bodyY + 3, width: 8, height: 8), .white)
            ellipse(CGRect(x: 16, y: bodyY + 3, width: 7, height: 8), .white)
            ellipse(CGRect(x: 5, y: 11, width: 5, height: 9), ink)
            if greeting {
                line(CGPoint(x: 24, y: 13), CGPoint(x: 29, y: alternate ? 5 : 8), ink, 3)
            } else {
                ellipse(CGRect(x: 23, y: pose == .stretching ? 7 : 12, width: 4, height: 8), ink)
            }
            eyes(at: CGPoint(x: 12, y: bodyY + 5), color: ink)
            ellipse(CGRect(x: 15, y: bodyY + 8, width: 6, height: 3), yellow)
            if pose == .grooming { ellipse(CGRect(x: 20, y: alternate ? 12 : 15, width: 6, height: 4), ink) }
        case .jelly:
            let squashed = sleeping || (pose == .walking && alternate)
            let bodyY: CGFloat = sleeping ? 13 : (squashed ? 9 : (pose == .stretching ? 1 : 4))
            let bodyHeight: CGFloat = 22 - bodyY
            let mint = NSColor(calibratedRed: 0.40, green: 0.88, blue: 0.64, alpha: 1)
            box(CGRect(x: squashed ? 3 : 6, y: bodyY, width: squashed ? 26 : 20, height: bodyHeight), bodyHeight / 2, mint)
            for offset: CGFloat in [7, 13, 19] {
                ellipse(CGRect(x: offset, y: 18, width: 6, height: 5), mint)
            }
            ellipse(CGRect(x: 10, y: bodyY + 2, width: 5, height: 3), .white.withAlphaComponent(0.55))
            eyes(at: CGPoint(x: 12, y: bodyY + 5), color: ink)
            ellipse(CGRect(x: 9, y: bodyY + 8, width: 3, height: 1.5), coral.withAlphaComponent(0.6))
            ellipse(CGRect(x: 22, y: bodyY + 8, width: 3, height: 1.5), coral.withAlphaComponent(0.6))
            if greeting {
                line(CGPoint(x: 24, y: 15), CGPoint(x: 29, y: alternate ? 6 : 9), mint, 3)
            } else if pose == .grooming {
                ellipse(CGRect(x: 19, y: alternate ? 10 : 13, width: 6, height: 5), mint)
            }
        default: break
        }
    }
}