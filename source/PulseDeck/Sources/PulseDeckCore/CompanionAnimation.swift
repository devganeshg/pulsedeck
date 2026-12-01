import Foundation

public struct CompanionAnimation {
    public enum Pose: String {
        case walking, sitting, grooming, stretching, looking, sleeping, greeting
    }

    public let pose: Pose
    public let progress: Double
    public let facingRight: Bool
    public let alternate: Bool

    public static func frame(elapsed: TimeInterval, idleSeconds: TimeInterval,
                             reduceMotion: Bool = false, greeting: Bool = false,
                             waking: Bool = false) -> CompanionAnimation {
        let time = elapsed.isFinite ? max(0, elapsed) : 0
        let phase = time.truncatingRemainder(dividingBy: 60)
        let progress = phase < 16 ? phase / 16 : (phase < 30 ? 1 : (phase < 46 ? 1 - (phase - 30) / 16 : 0))
        let pose: Pose
        if greeting { pose = .greeting }
        else if idleSeconds >= 90 { pose = .sleeping }
        else if reduceMotion { pose = .sitting }
        else if waking { pose = .stretching }
        else {
            switch phase {
            case 0..<16, 30..<46: pose = .walking
            case 16..<22, 50..<56: pose = .sitting
            case 22..<26, 56..<60: pose = .grooming
            case 26..<30: pose = .stretching
            default: pose = .looking
            }
        }
        return CompanionAnimation(pose: pose,
                                  progress: reduceMotion || pose == .sleeping || waking ? 1 : progress,
                                  facingRight: reduceMotion || pose == .sleeping || phase < 30,
                                  alternate: !reduceMotion && Int(phase) % 2 == 0)
    }
}