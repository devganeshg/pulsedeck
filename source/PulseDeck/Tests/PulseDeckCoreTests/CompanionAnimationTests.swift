import Foundation
import PulseDeckCore

func testCompanionAnimationBehaviorsAndAccessibility() throws {
    let poses: [(Double, CompanionAnimation.Pose)] = [
        (0, .walking), (16, .sitting), (22, .grooming), (26, .stretching),
        (30, .walking), (46, .looking), (50, .sitting), (56, .grooming)
    ]
    for (elapsed, pose) in poses {
        let frame = CompanionAnimation.frame(elapsed: elapsed, idleSeconds: 0)
        try expect(frame.pose == pose, "Scheduled companion pose at \(elapsed)")
    }
    for step in 0..<1200 {
        let frame = CompanionAnimation.frame(elapsed: Double(step) / 10, idleSeconds: 0)
        try expect((0...1).contains(frame.progress), "Walking remains inside its strip")
    }
    let right = CompanionAnimation.frame(elapsed: 8, idleSeconds: 0)
    let left = CompanionAnimation.frame(elapsed: 38, idleSeconds: 0)
    try expect(right.facingRight && !left.facingRight, "Pet faces its walking direction")
    try expect(right.progress == 0.5 && left.progress == 0.5, "Both walks cover the same path")
    try expect(CompanionAnimation.frame(elapsed: 8, idleSeconds: 90).pose == .sleeping, "Inactivity takes priority over the schedule")
    try expect(CompanionAnimation.frame(elapsed: 8, idleSeconds: 0, waking: true).pose == .stretching, "Wake-up triggers a stretch")
    try expect(CompanionAnimation.frame(elapsed: 8, idleSeconds: 0, waking: true).progress == 1, "Wake-up stretch stays at the resting spot")
    try expect(CompanionAnimation.frame(elapsed: 8, idleSeconds: 0, greeting: true).pose == .greeting, "Greeting overrides the normal schedule")
    let reduced = CompanionAnimation.frame(elapsed: 8, idleSeconds: 0, reduceMotion: true, waking: true)
    try expect(reduced.pose == .sitting && reduced.progress == 1 && !reduced.alternate, "Reduce Motion suppresses walking and pose cycling")
    let reducedGreeting = CompanionAnimation.frame(elapsed: 8, idleSeconds: 0, reduceMotion: true, greeting: true)
    try expect(reducedGreeting.pose == .greeting && !reducedGreeting.alternate, "Reduce Motion allows a static greeting")
}