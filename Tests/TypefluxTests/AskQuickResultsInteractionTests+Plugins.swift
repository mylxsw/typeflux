import AppKit
import Foundation
import Testing
@testable import Typeflux

/// Holds each stream open until the test has observed its intermediate output.
private final class AskControlledTextGenerator: AskTextGenerating, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [(system: String, user: String)] = []
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?

    var prompts: [(system: String, user: String)] { lock.withLock { requests } }

    func stream(systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            lock.withLock {
                self.continuation = continuation
                requests.append((systemPrompt, userPrompt))
            }
        }
    }

    func emit(_ piece: String) {
        lock.withLock { continuation }?.yield(piece)
    }

    func finish() {
        let current = lock.withLock {
            let current = continuation
            continuation = nil
            return current
        }
        current?.finish()
    }
}

/// Keyword plugins in the real launcher, driven by key presses. They live in
/// the quick results interaction suite: both swap the copy pasteboard, so they
/// must take turns.
extension AskQuickResultsInteractionTests {
    /// Translation with test engines: on this Mac or by the AI, text always English.
    @MainActor final class Translation {
        let device = AskTestTranslationEngine()
        let ai = AskTestTranslationEngine()
        var delivered: [String] = []
        var spoken: [String] = []
        var deliveryFails = false

        func install(in model: AskConversationModel) {
            let plugin = AskTranslatePlugin(onDevice: device, ai: ai, aiName: { "test-model" },
                                            detector: AskTestLanguageDetector(language: "en"))
            model.plugins = AskPluginSession(plugins: [plugin]) { AskTranslatePlugin.keywords }
            model.plugins.debounce = .milliseconds(10)
            model.deliverText = { [unowned self] text in
                if deliveryFails { throw TextDeliveryError.noInput }
                delivered.append(text)
            }
            model.speak = { [unowned self] text, _ in spoken.append(text) }
        }
    }

    static let backspace: UInt16 = 51

    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition(), "timed out")
    }
}
