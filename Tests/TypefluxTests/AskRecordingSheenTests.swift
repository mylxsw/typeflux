import AppKit
import QuartzCore
import Testing
@testable import Typeflux

@Suite("Ask recording sheen", .exclusiveUIState)
@MainActor
struct AskRecordingSheenTests {
    @Test func shownOnlyWhileListeningAndNotUnderReduceMotion() {
        #expect(AskVoiceBorder.showsSheen(listening: true, reduceMotion: false))
        #expect(!AskVoiceBorder.showsSheen(listening: true, reduceMotion: true))
        #expect(!AskVoiceBorder.showsSheen(listening: false, reduceMotion: false))
    }

    @Test func gradientCoversTheEdgeAtEveryAngle() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        let frame = AskRecordingSheen.gradientFrame(for: bounds)
        #expect(frame.width == 500 && frame.height == 500)
        #expect(frame.midX == bounds.midX && frame.midY == bounds.midY)
    }

    @Test func edgeStrokeStaysInsideTheCard() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
        let path = AskRecordingSheen.edgePath(in: bounds, cornerRadius: 26, lineWidth: 2)
        let box = path.boundingBoxOfPath
        #expect(box == bounds.insetBy(dx: 1, dy: 1))
        #expect(AskRecordingSheen.edgePath(in: .zero, cornerRadius: 26, lineWidth: 2).isEmpty)
        // A radius larger than the card is clamped instead of producing an invalid path.
        let small = CGRect(x: 0, y: 0, width: 10, height: 10)
        let tiny = AskRecordingSheen.edgePath(in: small, cornerRadius: 26, lineWidth: 2)
        #expect(!tiny.isEmpty)
    }

    @Test func rotationIsAnEndlessRenderServerAnimation() {
        let animation = AskRecordingSheen.rotation()
        #expect(animation.keyPath == "transform.rotation.z")
        #expect(animation.duration == AskRecordingSheen.period)
        #expect(animation.repeatCount == .infinity)
        #expect(!animation.isRemovedOnCompletion)
    }

}
