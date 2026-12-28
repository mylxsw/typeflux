import AppKit
import Foundation
import Testing
@testable import Typeflux

/// The word book from the real launcher: ⌘S stars the word on screen, and using
/// a result keeps the word it looked up.
extension AskQuickResultsInteractionTests {
    static let sKey: UInt16 = 1

    @MainActor final class WordBookTranslation {
        let store = makeTestWordBook()
        let device = AskTestTranslationEngine()

        func install(in model: AskConversationModel) {
            model.wordBook = AskWordBookRecorder(store: store)
            let plugin = AskTranslatePlugin(onDevice: device, ai: AskTestTranslationEngine(), wordBook: store,
                                            aiName: { "test-model" }, detector: AskTestLanguageDetector(language: "en"))
            model.plugins = AskPluginSession(plugins: [plugin]) { AskTranslatePlugin.keywords }
            model.plugins.debounce = .milliseconds(10)
            model.connectWordBook(to: model.plugins)
        }
    }
}
