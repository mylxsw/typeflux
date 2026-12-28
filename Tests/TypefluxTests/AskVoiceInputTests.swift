import AppKit
import Testing
@testable import Typeflux

@MainActor
final class AskTestVoiceRecorder: AskVoiceRecording {
    var starts = 0, stops = 0, cancels = 0
    var holdStart = false, holdTranscript = false
    var startError = false
    var transcript = "spoken words"
    private var startGate: CheckedContinuation<Void, Never>?
    private var transcriptGate: CheckedContinuation<Void, Never>?
    func start() async throws {
        starts += 1
        if holdStart { await withCheckedContinuation { startGate = $0 } }
        if startError { throw NSError(domain: "Microphone unavailable", code: 1) }
    }
    func transcribe() async throws -> String {
        stops += 1
        if holdTranscript { await withCheckedContinuation { transcriptGate = $0 } }
        return transcript
    }
    func cancel() async { cancels += 1 }
    func releaseStart() { startGate?.resume(); startGate = nil }
    func releaseTranscript() { transcriptGate?.resume(); transcriptGate = nil }
}

/// Command-line test runners cannot become the active application. Keep the
/// destination validation deterministic while exercising real NSTextView edits.
@MainActor
final class AskTestVoiceWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

@Suite("Ask voice transaction", .serialized, .exclusiveUIState)
@MainActor
struct AskVoiceInputTests {

    @Test func buttonHelpUsesConfiguredShortcutAndOmitsUnassignedShortcut() {
        let binding = HotkeyBinding(keyCode: 0, modifierFlags: UInt(NSEvent.ModifierFlags.command.rawValue))
        #expect(AskVoiceButton.help(shortcut: binding).contains(HotkeyFormat.display(binding)))
        #expect(AskVoiceButton.help(shortcut: nil) == L("ask.voice.buttonHint"))
    }

    @Test func historyPullRequiresTopStartThresholdAndRelease() {
        var gesture = AskHistoryPullGesture()
        gesture.begin(atTop: false)
        gesture.update(overscroll: 200)
        #expect({ gesture.end() }() == false)
        gesture.begin(atTop: true)
        gesture.update(overscroll: AskHistoryPullGesture.threshold - 1)
        #expect({ gesture.end() }() == false)
        gesture.begin(atTop: true)
        gesture.update(overscroll: AskHistoryPullGesture.threshold)
        gesture.update(overscroll: 10) // letting the band recede keeps the peak
        #expect({ gesture.end() }() == true)
        #expect({ gesture.end() }() == false)
        gesture.begin(atTop: true)
        gesture.update(overscroll: 200)
        #expect({ gesture.end(cancelled: true) }() == false)
        gesture.update(overscroll: 200) // momentum bounce after release is ignored
        #expect({ gesture.end() }() == false)
    }

}
