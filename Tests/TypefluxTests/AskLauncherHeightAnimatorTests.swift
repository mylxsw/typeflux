import AppKit
import Testing
@testable import Typeflux

@Suite("Launcher height motion", .serialized, .exclusiveUIState)
@MainActor
struct AskLauncherHeightAnimatorTests {
    @Test func nativeUpdatesHaveIntermediateFramesAndReducedMotionFinishesImmediately() async throws {
        let animator = AskLauncherHeightAnimator()
        var samples: [CGFloat] = []
        // Leave enough motion to observe real timer callbacks on a loaded host.
        // The default spring's timing is verified by the pure motion tests above.
        animator.update(from: 120, to: 550, animated: true, rate: 8) { samples.append($0) }
        for _ in 0..<400 {
            if samples.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(samples.count >= 2)
        #expect(samples.allSatisfy { $0 > 120 && $0 < 550 })
        animator.update(from: samples.last ?? 120, to: 200, animated: false) { samples.append($0) }
        #expect(samples.last == 200)
        let count = samples.count
        try await Task.sleep(for: .milliseconds(60))
        #expect(samples.count == count, "cancelled animation cannot overwrite the new height")
    }

}
