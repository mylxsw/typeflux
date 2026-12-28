import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Translation stack presentation", .exclusiveUIState)
@MainActor
struct AskTranslationStackViewTests {
    @Test func resultActionsUseTheFirstItemForReturnAndTheSelectedItemForInsertion() {
        let first = AskTranslationResult(service: .device, name: "Device", state: .done("first"))
        let ai = AskTranslationResult(service: .ai(), name: "AI", state: .done("second"))
        let failure = AskTranslationResult(service: .provider(.deepl), name: "DeepL",
                                           state: .failed(.init(message: "quota", recovery: .skip)))
        let stack = AskTranslationStack(results: [first, ai, failure], source: "en", target: "fr", interface: .english,
                                        submitted: true, isLookup: false)
        var output = AskPluginOutput(body: "first", original: "Original", meta: [], source: "Device",
                                     actions: [AskTranslatePlugin.copyAction("first", shortcut: .enter)],
                                     translation: stack)
        output.selectedItem = 1
        #expect(output.action(for: .enter)?.kind == .copy("first"))
        #expect(output.action(for: .optionEnter)?.kind == .writeBack("second"))
        #expect(output.action(for: .commandC)?.kind == .copy("second"))
        #expect(output.action(for: .commandR) != nil)
        output.selectedItem = 2
        #expect(output.action(for: .commandC) == nil && output.action(for: .optionEnter) == nil)
        output.selectedItem = 99
        #expect(output.action(for: .optionEnter) == nil)
        let display = AskPluginDisplay(
            title: "Translation",
            symbol: "translate",
            phase: .done(.init(mode: .onSubmit, title: ""), output)
        )
        #expect(AskPluginResultsView.hint(for: display) == L("ask.translation.stack.hint"))
        #expect(AskPluginResultsView
            .cardHeight(output: output, failure: nil, comparing: false) == AskTranslationStackView.height(stack))
        #expect(AskTranslationStackView.height(stack, comparing: true) > AskTranslationStackView.height(stack))
        let ready = AskPluginDisplay(title: "Translation", symbol: "translate",
                                     phase: .ready(.init(mode: .onSubmit, title: "")), translation: true)
        #expect(AskPluginResultsView.mainHeight(ready) == AskPluginResultsView.rowHeight + 38)
    }

    @Test func configurationLanguageManagementAndSwapReachTheLauncher() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let model = fixture.model
        model.translationSettingsModel = AskTranslationSettingsModel(store: model.modelLibrary.settings,
                                                                     credentials: AskTestTranslationCredentials())
        #expect(model.performPluginAction(.init(kind: .configureTranslation(.deepl), title: "", symbol: "")) == .stay)
        #expect(model.translationSettingsModel.editing == .deepl)
        model.translationSettingsModel.cancelEdit()
        var opened: [URL] = []
        model.openURL = { opened.append($0) }
        #expect(model.performPluginAction(.init(kind: .manageTranslationLanguages, title: "", symbol: "")) == .stay)
        #expect(opened == [AskTranslationSettingsModel.languagePackagesURL])
        let plugin = AskTranslatePlugin(onDevice: AskTestTranslationEngine(), ai: nil,
                                        detector: AskTestLanguageDetector(language: "en"))
        model.plugins = AskPluginSession(plugins: [plugin]) { AskTranslatePlugin.keywords }
        model.plugins.debounce = .zero
        model.plugins.enter(AskTranslatePlugin.keywords[0])
        model.plugins.update(text: "Original.", selection: nil, language: .english)
        for _ in 0 ..< 200 where model.plugins.output == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.performPluginAction(.init(
            kind: .swapTranslation("Bonjour.", source: "fr", target: "en"),
            title: "",
            symbol: ""
        )) == .stay)
        for _ in 0 ..< 200
            where model.plugins.output?.original != "Bonjour." {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.launcherDraft.text == "Bonjour.")
        #expect(model.plugins.output?.translation?.source == "fr" && model.plugins.output?.translation?.target == "en")
        #expect(model.plugins.output?.translation?.submitted == false)
    }

}
