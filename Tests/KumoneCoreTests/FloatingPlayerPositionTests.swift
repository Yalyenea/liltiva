import Foundation
import Testing
@testable import KumoneCore

@Suite struct FloatingPlayerPositionTests {
    private let panel = CGSize(width: 372, height: 62)

    @Test func remembersDroppedPointOnOffsetPortraitDisplay() throws {
        let portrait = CGRect(x: 1470, y: -89, width: 800, height: 1250)
        let drop = CGPoint(x: 1604, y: 274)
        let position = FloatingPlayerPosition(displayID: "portrait", origin: drop, in: portrait)
        let data = try PropertyListEncoder().encode(position)
        let restored = try PropertyListDecoder().decode(FloatingPlayerPosition.self, from: data)

        #expect(restored.displayID == "portrait")
        #expect(restored.origin(in: portrait, size: panel) == drop)
        // Moving that same display to the other side preserves its local coordinates.
        let rearranged = CGRect(x: -800, y: -324, width: 800, height: 1280)
        #expect(restored.origin(in: rearranged, size: panel) == CGPoint(x: -666, y: 39))
    }

    @Test func clampsToRemainingDisplayWhenTheOriginalIsUnplugged() {
        let portrait = CGRect(x: -1024, y: -340, width: 1024, height: 1280)
        let position = FloatingPlayerPosition(displayID: "portrait", origin: CGPoint(x: -400, y: 840), in: portrait)
        let remaining = CGRect(x: 0, y: 48, width: 800, height: 600)
        #expect(position.origin(in: remaining, size: panel) == CGPoint(x: 428, y: 586))
    }

    @Test func resizingEitherEdgeKeepsTheOppositeEdgeAndHeightFixed() {
        let bounds = CGRect(x: -800, y: 32, width: 800, height: 800)
        let original = CGRect(origin: CGPoint(x: -680, y: 60), size: panel)
        let widened = FloatingPlayerResizeEdge.left.resizedFrame(original, by: -200, minimumWidth: 320, in: bounds)
        #expect(widened == CGRect(x: -800, y: 60, width: 492, height: 62))

        let narrowed = FloatingPlayerResizeEdge.right.resizedFrame(original, by: -200, minimumWidth: 320, in: bounds)
        #expect(narrowed == CGRect(x: -680, y: 60, width: 320, height: 62))
    }
}
