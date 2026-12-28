import AppKit
import Foundation
import Testing
@testable import Typeflux

/// Records the live handlers so a test can play the microphone and recogniser.
@MainActor
final class AskLiveTestRecorder: AskVoiceRecording {
    var level: (@MainActor (Float) -> Void)?
    var transcript: (@MainActor (String, Bool) -> Void)?
    var holdTranscript = false
    private(set) var stops = 0
    private var released = false
    private var gate: CheckedContinuation<Void, Never>?

    func observe(level: @escaping @MainActor (Float) -> Void,
                 transcript: @escaping @MainActor (String, Bool) -> Void) {
        self.level = level
        self.transcript = transcript
    }
    func start() async throws {}
    func transcribe() async throws -> String {
        stops += 1
        if holdTranscript, !released { await withCheckedContinuation { gate = $0 } }
        return "done"
    }
    func cancel() async {}
    /// Lets a held transcription finish, now or as soon as it starts.
    func release() { released = true; gate?.resume(); gate = nil }
}

@Suite("Ask voice live data", .serialized, .exclusiveUIState)
@MainActor
struct AskVoiceLiveTests {
    @Test func levelsArePublishedAtMostEveryIntervalKeepingThePeak() {
        let live = AskVoiceLive()
        var clock: TimeInterval = 10
        live.now = { clock }
        live.receive(level: 0.3)
        #expect(live.levels.last == 0.3)
        #expect(live.levels.count == AskVoiceLive.barCount)
        clock += 0.01
        live.receive(level: 0.9)
        clock += 0.01
        live.receive(level: 0.2)
        #expect(live.levels.last == 0.3, "too soon for another bar")
        clock += AskVoiceLive.levelInterval
        live.receive(level: 0.1)
        #expect(live.levels.last == 0.9, "the loudest level since the last bar")
        #expect(live.levels.dropLast().last == 0.3)
        #expect(live.levels.count == AskVoiceLive.barCount)
    }

    @Test func levelsAreClampedToTheUnitRange() {
        let live = AskVoiceLive()
        var clock: TimeInterval = 0
        live.now = { clock }
        live.receive(level: 4)
        #expect(live.levels.last == 1)
        clock += 1
        live.receive(level: -1)
        #expect(live.levels.last == 0)
        clock += 1
        live.receive(level: .nan)
        #expect(live.levels.last == 0)
    }

    @Test func resetClearsLevelsTextAndStart() {
        let live = AskVoiceLive()
        let start = Date()
        live.reset(startedAt: start)
        live.receive(level: 0.5)
        live.receive(text: "hello", isFinal: false)
        #expect(live.startedAt == start)
        live.reset()
        #expect(live.levels == AskVoiceLive.silence)
        #expect(live.transcript.isEmpty)
        #expect(live.startedAt == nil)
    }

    @Test func transcriptSplitsCommittedTextFromTheGuessAfterIt() {
        var transcript = AskVoiceTranscript()
        transcript.apply("  ", isFinal: true)
        #expect(transcript.isEmpty)
        transcript.apply("帮我翻译", isFinal: false)
        #expect(transcript.confirmed.isEmpty)
        #expect(transcript.pending == "帮我翻译")
        transcript.apply("帮我翻译成英文，", isFinal: true)
        #expect(transcript.confirmed == "帮我翻译成英文，")
        #expect(transcript.pending.isEmpty)
        transcript.apply("帮我翻译成英文，语气正式", isFinal: false)
        #expect(transcript.confirmed == "帮我翻译成英文，")
        #expect(transcript.pending == "语气正式")
        transcript.apply("完全不同的结果", isFinal: false)
        #expect(transcript.confirmed.isEmpty, "a rewrite no longer starts with the committed text")
        #expect(transcript.pending == "完全不同的结果")
    }

    @Test func waveformBarsGrowWithTheLevel() {
        #expect(AskLevelWaveform.barHeight(level: 0) == 4)
        #expect(AskLevelWaveform.barHeight(level: 1) == AskLevelWaveform.maximumHeight)
        #expect(AskLevelWaveform.barHeight(level: 2) == AskLevelWaveform.maximumHeight)
        #expect(AskLevelWaveform.barHeight(level: .nan) == 4)
        #expect(AskVoiceOrb.scale(level: 0) == 0.9)
        #expect(AskVoiceOrb.scale(level: 1) == 1.15)
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(condition())
    }
}
