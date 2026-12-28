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

    @Test func modelActionsSpeakCompareFoldAndRecoverFromFailedWriteBack() async throws {
        try await withPasteboard { pasteboard in
            let translation = Translation()
            let fixture = try AskTestFixture()
            defer { fixture.model.resetSession() }
            let model = fixture.model
            translation.install(in: model)
            #expect(model.performPluginAction(AskPluginAction(kind: .speak("hola", language: "es"), title: "", symbol: "")) == .stay)
            #expect(translation.spoken == ["hola"])
            #expect(model.performPluginAction(AskPluginAction(kind: .compare, title: "", symbol: "")) == .stay)
            #expect(model.plugins.comparing)
            _ = model.plugins.detect(in: "fy hello")
            model.launcherDraft.text = "hello"
            model.foldLauncherKeyword()
            #expect(model.launcherDraft.text == "fy hello" && !model.plugins.isActive)
            model.foldLauncherKeyword()
            #expect(model.launcherDraft.text == "fy hello", "nothing to fold outside keyword mode")
            translation.deliveryFails = true
            #expect(model.performPluginAction(AskPluginAction(kind: .writeBack("texto"), title: "", symbol: "")) == .close)
            try await settle { pasteboard.string(forType: .string) == "texto" }
            #expect(model.commandFeedback == L("ask.plugin.writeBack.failed"))
            model.deliverText = nil
            model.writeBack("plain")
            #expect(pasteboard.string(forType: .string) == "plain")
            var opened: [URL] = []
            model.openURL = { opened.append($0) }
            let link = try #require(URL(string: "https://example.com/?q=x"))
            #expect(model.performPluginAction(AskPluginAction(kind: .open(link), title: "", symbol: "")) == .close)
            #expect(opened == [link])
            model.copyPluginText("kept")
            #expect(pasteboard.string(forType: .string) == "kept" && model.commandFeedback == L("ask.plugin.copied"))
            #expect(model.launcherKeywords == AskPluginRegistry.defaultKeywords)
            #expect(model.makeLauncherPlugins().map(\.id) == AskPluginRegistry.pluginIDs)
        }
    }
}
