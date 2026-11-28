import CoreGraphics
import Foundation
import PulseDeckCore

private let primaryVisibleFrame = CGRect(x: 0, y: 23, width: 1_440, height: 877)

func testPlacementPreservesValidNegativeCoordinates() throws {
    let left = CGRect(x: -1_280, y: 0, width: 1_280, height: 800)
    let saved = CGRect(x: -1_200, y: 100, width: 300, height: 200)
    let restored = WindowPlacement.clamp(saved, to: [primaryVisibleFrame, left], primaryFrame: primaryVisibleFrame)
    try expect(restored == saved, "Valid negative-origin screens must not be moved to primary")
    let below = CGRect(x: 0, y: -900, width: 1_440, height: 900)
    let lowerSaved = CGRect(x: 20, y: -850, width: 300, height: 200)
    try expect(WindowPlacement.clamp(lowerSaved, to: [primaryVisibleFrame, below], primaryFrame: primaryVisibleFrame) == lowerSaved, "Negative vertical coordinates are valid too")
}

func testPlacementDisconnectedScreenMovesToPrimary() throws {
    let saved = CGRect(x: -1_200, y: 100, width: 300, height: 200)
    let restored = WindowPlacement.clamp(saved, to: [primaryVisibleFrame], primaryFrame: primaryVisibleFrame)
    try expect(restored == CGRect(x: 0, y: 100, width: 300, height: 200), "A disconnected left screen restores onto primary")
}

func testPlacementOffscreenUsesPrimaryNotNearestScreen() throws {
    let secondary = CGRect(x: 1_440, y: 0, width: 1_280, height: 800)
    let saved = CGRect(x: 4_000, y: 3_000, width: 300, height: 200)
    let restored = WindowPlacement.clamp(saved, to: [secondary, primaryVisibleFrame], primaryFrame: primaryVisibleFrame)
    try expect(restored == CGRect(x: 1_140, y: 700, width: 300, height: 200), "Wholly offscreen frames return to explicit primary, not the first or nearest screen")
}

func testPlacementClampsOversizedDimensions() throws {
    let saved = CGRect(x: 0, y: 0, width: 3_000, height: 2_000)
    let restored = WindowPlacement.clamp(saved, to: [primaryVisibleFrame], primaryFrame: primaryVisibleFrame)
    try expect(restored == primaryVisibleFrame, "Oversized windows shrink to usable screen bounds")
}

func testPlacementMakesTitleRegionReachable() throws {
    let saved = CGRect(x: 1_300, y: 850, width: 300, height: 200)
    let restored = WindowPlacement.clamp(saved, to: [primaryVisibleFrame], primaryFrame: primaryVisibleFrame)
    try expect(restored == CGRect(x: 1_140, y: 700, width: 300, height: 200), "Clamp top and right so the entire title region remains reachable")
    let bottom = CGRect(x: 20, y: -100, width: 300, height: 200)
    try expect(WindowPlacement.clamp(bottom, to: [primaryVisibleFrame], primaryFrame: primaryVisibleFrame).minY == 23, "Respect dock/menu-bar excluded visible bounds")
}

func testPlacementUsesLargestScreenIntersection() throws {
    let left = CGRect(x: -1_280, y: 0, width: 1_280, height: 800)
    let saved = CGRect(x: -250, y: 100, width: 300, height: 200)
    let restored = WindowPlacement.clamp(saved, to: [primaryVisibleFrame, left], primaryFrame: primaryVisibleFrame)
    try expect(restored == CGRect(x: -300, y: 100, width: 300, height: 200), "A spanning window remains on the screen containing most of it")
}

func testPlacementHandlesMissingAndInvalidFrames() throws {
    let saved = CGRect(x: 10, y: 50, width: 300, height: 200)
    try expect(WindowPlacement.clamp(saved, to: [], primaryFrame: primaryVisibleFrame) == saved, "Primary is a fallback when visible-frame enumeration is empty")
    let invalid = CGRect(x: CGFloat.nan, y: CGFloat.infinity, width: 300, height: 200)
    let restored = WindowPlacement.clamp(invalid, to: [primaryVisibleFrame], primaryFrame: primaryVisibleFrame)
    try expect(restored == CGRect(x: 0, y: 700, width: 300, height: 200), "Corrupt origins restore to a reachable primary corner")
    try expect(WindowPlacement.clamp(saved, to: [.zero], primaryFrame: .zero) == .zero, "No usable screen returns an explicitly empty frame")
}

func testPlacementCodableRoundTrip() throws {
    let original = WindowPlacement(frame: CGRect(x: -1_200, y: 100, width: 300, height: 200), screenIdentifier: "left-display")
    let data = try JSONEncoder().encode(original)
    let restored = try JSONDecoder().decode(WindowPlacement.self, from: data)
    try expect(restored == original, "Frame and optional screen identifier persist separately from preferences")
    try expect(WindowPlacement(frame: .zero).screenIdentifier == nil, "Screen identifier is optional")
}
