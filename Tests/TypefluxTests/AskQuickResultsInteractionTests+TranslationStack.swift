import AppKit
import SwiftUI
import Testing
@testable import Typeflux

extension AskQuickResultsInteractionTests {
    @MainActor private final class TranslationStackFixture {
        let device = AskTestTranslationEngine()
        let ai = AskTestTranslationEngine()
        let deepl = AskTestTranslationEngine()
        let dictionary = AskTestWordLookup(answer: .card(AskWordCard(
            headword: "serendipity", translation: "机缘巧合；意外之喜",
            phonetics: [.init(label: "UK", text: "/ˌserənˈdɪpəti/"), .init(label: "US", text: "/ˌserənˈdɪpəti/")],
            senses: [.init(pos: "n.", meanings: ["意外发现珍奇事物的本领", "机缘巧合；意外之喜"])],
            forms: [.init(label: "复数", value: "serendipities")],
            examples: [.init(source: "It was pure **serendipity** that we met.", target: "我们相遇纯属机缘巧合。"),
                       .init(source: "Many discoveries come from **serendipity**.", target: "许多发现源于意外的好运。")],
            synonyms: ["luck", "chance", "fluke", "good fortune"]
        )))
        let store = makeTestWordBook()
        var services: [AskTranslationService] = [.device, .ai(), .provider(.deepl, enabled: true)]
        var delivered: [String] = []

        func install(_ model: AskConversationModel) {
            deepl.response = "DeepL translation"
            let settings = AskTranslationSettings(services: services)
            let plugin = AskTranslatePlugin(onDevice: device, ai: ai, dictionary: dictionary, wordBook: store,
                                            aiName: { "Typeflux Cloud" }, serviceSettings: { settings },
                                            service: { [deepl] _ in deepl }, fanout: AskTranslationFanout(),
                                            serviceName: { service in
                                                switch service.kind {
                                                case .device: L("ask.translation.stack.deviceTitle")
                                                case .ai: service.id == "second" ? "AI · Second model" : "AI · Typeflux Cloud"
                                                case let .provider(provider): provider.title
                                                }
                                            },
                                            detector: AskTestLanguageDetector(language: "en"))
            model.translationSettingsModel = AskTranslationSettingsModel(store: model.modelLibrary.settings,
                                                                         credentials: AskTestTranslationCredentials())
            model.wordBook = AskWordBookRecorder(store: store)
            model.plugins = AskPluginSession(plugins: [plugin]) { AskTranslatePlugin.keywords }
            model.plugins.debounce = .milliseconds(5)
            model.connectWordBook(to: model.plugins)
            model.deliverText = { [weak self] in self?.delivered.append($0) }
        }
    }

    private func translationWait(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 400 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), "Translation did not settle")
    }

    /// Actual launcher windows on macOS; fixed local engines make captures repeatable.
}
