import AVFoundation
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct ScreenRecordingDevicePreviewTests {
    @Test func `microphone meter reads PCM samples and ignores video buffers`() async throws {
        let sample = try ScreenRecordingMediaTests.audioSample(at: 100)
        let meter = ScreenRecordingAudioMeter()
        meter.update(sample)
        #expect(meter.level > 0.19 && meter.level < 0.21)
        #expect(try ScreenRecordingAudioMeter.amplitude(ScreenRecordingMediaTests.videoSample(at: 100)) == 0)
    }
}
