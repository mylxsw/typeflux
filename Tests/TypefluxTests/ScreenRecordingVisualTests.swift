import AppKit
import Testing
@testable import Typeflux

@Suite("Screen recording export and capture controls", .exclusiveUIState)
@MainActor
struct ScreenRecordingVisualTests {
    @Test func `GIF keeps the elapsed duration when it exceeds the limit`() async throws {
        let fixture = ScreenRecordingCoordinatorTests.Fixture()
        await fixture.setup()
        fixture.model.options.framesPerSecond = 15
        fixture.model.options.format = .gif
        fixture.engine.seconds = 26
        fixture.model.options.countdown = 0
        fixture.model.start(); await fixture.model.pendingTask?.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(fixture.model.elapsed == 26)
        await fixture.clean()
    }
}
