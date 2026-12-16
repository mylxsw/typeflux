import Foundation
import Testing
@testable import Typeflux

@Suite("Ask translation languages")
struct AskTranslationLanguagesTests {
    @Test func codesAndDefaults() {
        #expect(AskTranslationLanguages.code(for: .english) == "en")
        #expect(AskTranslationLanguages.code(for: .simplifiedChinese) == "zh-Hans")
        #expect(AskTranslationLanguages.code(for: .traditionalChinese) == "zh-Hant")
        #expect(AskTranslationLanguages.code(for: .japanese) == "ja")
        #expect(AskTranslationLanguages.code(for: .korean) == "ko")
        #expect(AskTranslationLanguages.defaultSecond(for: .simplifiedChinese) == "zh-Hans")
        #expect(AskTranslationLanguages.defaultSecond(for: .english) == "zh-Hans")
        #expect(AskTranslationLanguages.name("ja", in: .english) == "Japanese")
        #expect(AskTranslationLanguages.name("en", in: .simplifiedChinese) == "英语")
    }

    @Test func directionUsesTheEnglishPair() {
        #expect(AskTranslationLanguages.target(source: "en", primary: "en", second: "zh-Hans", preset: nil) == "zh-Hans")
        #expect(AskTranslationLanguages.target(source: "zh-Hans", primary: "en", second: "zh-Hans", preset: nil) == "en")
        #expect(AskTranslationLanguages.target(source: nil, primary: "en", second: "zh-Hans", preset: nil) == "zh-Hans")
        #expect(AskTranslationLanguages.target(source: "en", primary: "en", second: "zh-Hans", preset: "ja") == "ja")
        #expect(AskTranslationLanguages.target(source: "en", primary: "en", second: "zh-Hans", preset: "") == "zh-Hans")
    }

    @Test func languagesCompareByBase() {
        #expect(AskTranslationLanguages.sameLanguage("en-US", "en"))
        #expect(!AskTranslationLanguages.sameLanguage("zh-Hans", "zh-Hant"))
        #expect(AskTranslationLanguages.sameLanguage("zh-TW", "zh-Hant"))
        #expect(AskTranslationLanguages.sameLanguage("zh", "zh-Hans"))
    }

    @Test func tabCyclesTargetsSkippingTheSource() {
        let cycle = AskTranslationLanguages.cycle(primary: "zh-Hans", second: "en")
        #expect(cycle.prefix(3) == ["zh-Hans", "en", "ja"])
        #expect(Set(cycle).count == cycle.count)
        #expect(AskTranslationLanguages.step(from: "zh-Hans", by: 1, primary: "zh-Hans", second: "en", skipping: "en") == "ja")
        #expect(AskTranslationLanguages.step(from: "zh-Hans", by: -1, primary: "zh-Hans", second: "en", skipping: "en")
            == cycle.last)
        #expect(AskTranslationLanguages.step(from: "xx", by: 1, primary: "zh-Hans", second: "en", skipping: nil) == "zh-Hans")
    }

    @Test func theSystemDetectorReadsClearText() {
        let detector = AskLanguageDetector()
        #expect(detector.detect("The quick brown fox jumps over the lazy dog.", hints: ["zh-Hans", "en"]) == "en")
        #expect(detector.detect("明天下午三点开会，记得带上周报。", hints: ["zh-Hans", "en"]) == "zh-Hans")
        #expect(detector.detect("", hints: []) == nil)
    }
}

@Suite("Ask translate plugin", .exclusiveUIState)
struct AskTranslatePluginTests {
    private func plugin(local: Bool = true, ai: AskTestTranslationEngine? = AskTestTranslationEngine(),
                        source: String? = "en") -> (AskTranslatePlugin, AskTestTranslationEngine) {
        let device = AskTestTranslationEngine(available: local)
        return (AskTranslatePlugin(onDevice: device, ai: ai, aiName: { "gpt-test" },
                                   detector: AskTestLanguageDetector(language: source)), device)
    }

    private func request(_ text: String = "Hello world", origin: AskPluginRequest.Origin = .argument,
                         options: [String: String] = [:]) -> AskPluginRequest {
        AskPluginRequest(text: text, origin: origin, keyword: AskTranslatePlugin.keywords[0], options: options,
                         interfaceLanguage: .simplifiedChinese)
    }

    @Test func `detects both directions across interface languages`() async {
        var translate = AskTranslatePlugin(
            onDevice: AskTestTranslationEngine(),
            ai: nil,
            detector: AskLanguageDetector()
        )
        for language in [AppLanguage.english, .simplifiedChinese, .traditionalChinese, .japanese, .korean] {
            for (text, source, target) in [("The weather is beautiful today.", "en", "zh-Hans"),
                                           ("明天下午三点开会，记得带上周报。", "zh-Hans", "en"),
                                           ("你好", "zh-Hans", "en")] {
                let input = AskPluginRequest(text: text, origin: .argument, keyword: AskTranslatePlugin.keywords[0],
                                             options: [:], interfaceLanguage: language)
                let plan = await translate.plan(input)
                #expect(plan.values["source"] == source)
                #expect(plan.values["target"] == target)
            }
        }
        translate.secondLanguage = { _ in "ja" }
        let english = await translate.plan(request("The meeting starts at three."))
        let japanese = await translate.plan(request("明日の会議は何時に始まりますか？"))
        #expect(english.values["target"] == "ja")
        #expect(japanese.values["target"] == "en")
        let third = await translate.plan(request("明天下午三点开会，记得带上周报。"))
        #expect(third.values["source"] == "zh-Hans" && third.values["target"] == "ja")
        let fixed = await translate.plan(request("明日は晴れるでしょう。", options: ["target": "fr"]))
        #expect(fixed.values["target"] == "fr")
        translate.secondLanguage = { _ in "en" }
        let legacy = await translate.plan(request("Hello"))
        #expect(legacy.values["target"] == "zh-Hans")
    }

    @Test func describesItself() {
        let (translate, _) = plugin()
        #expect(translate.id == "translate")
        #expect(!translate.title.isEmpty && translate.symbol == "translate")
        #expect(translate.defaultKeywords.map(\.keyword) == ["fy", "tr", "翻译", "dict", "词典"])
        #expect(translate.placeholder(selectionLines: nil) == L("ask.plugin.translate.placeholder"))
        #expect(translate.placeholder(selectionLines: 0) == L("ask.plugin.translate.placeholder"))
        #expect(translate.placeholder(selectionLines: 2) == L("ask.plugin.translate.placeholder.selection", 2))
        #expect(translate.chipDetail(for: AskTranslatePlugin.keywords[0], language: .english) == nil)
        let japanese = AskKeyword(keyword: "fyja", pluginID: "translate", options: ["target": "ja"])
        #expect(translate.chipDetail(for: japanese, language: .english) == "Japanese")
    }

    @Test func typedTextTranslatesWhileTypingOnThisMac() async {
        let (translate, _) = plugin()
        let plan = await translate.plan(request())
        #expect(plan.mode == .live)
        #expect(plan.values == ["source": "en", "target": "zh-Hans", "engine": "device"])
        #expect(plan.meta.map(\.text) == [AskTranslationLanguages.name("en", in: .simplifiedChinese),
                                           AskTranslationLanguages.name("zh-Hans", in: .simplifiedChinese)])
        #expect(plan.meta.last?.emphasized == true)
        #expect(plan.title == L("ask.plugin.translate.wordCard"))
    }

    @Test func theSelectionAndTheAIWaitForReturn() async {
        let (translate, _) = plugin()
        let selection = await translate.plan(request("one\ntwo", origin: .selection))
        #expect(selection.mode == .onSubmit, "the selection is only translated after Return")
        #expect(selection.title == L("ask.plugin.translate.selection", 2))
        let (remote, _) = plugin(local: false)
        let typed = await remote.plan(request())
        #expect(typed.mode == .onSubmit, "nothing leaves the Mac while typing")
        #expect(typed.values["engine"] == "fanout")
        let asked = await translate.plan(request(options: ["engine": "ai"]))
        #expect(asked.mode == .onSubmit && asked.values["engine"] == "ai")
        let unknown = await plugin(source: nil).0.plan(request())
        #expect(unknown.values["source"] == nil && unknown.meta.count == 1)
        let preset = await translate.plan(request(options: ["target": "ja"]))
        #expect(preset.values["target"] == "ja")
    }

    @Test func runsOnTheChosenEngineWithActions() async throws {
        let ai = AskTestTranslationEngine()
        let (translate, device) = plugin(ai: ai)
        let local = try await translate.run(request(), plan: await translate.plan(request()))
        #expect(local.body == "[zh-Hans] Hello world")
        #expect(device.requests.count == 1 && ai.requests.isEmpty)
        #expect(!local.sourceIsAI && local.source == L("ask.translation.stack.deviceTitle") && local.note == nil)
        #expect(local.action(for: .enter)?.kind == .copy(local.body))
        #expect(local.action(for: .optionEnter)?.kind == .writeBack(local.body))
        #expect(local.action(for: .optionEnter)?.title == L("ask.plugin.action.insert"))
        #expect(local.action(for: .commandR) != nil)
        #expect(local.action(for: .commandD)?.kind == .compare)
        #expect(local.translation?.results.first?.completedText == local.body)
        #expect(local.translation?.submitted == false)

        let selected = request("Hello", origin: .selection)
        let replaced = try await translate.run(selected, plan: await translate.plan(selected))
        #expect(replaced.action(for: .optionEnter)?.title == L("ask.plugin.action.replace"))

        let (remote, _) = plugin(local: false, ai: ai)
        let fallback = try await remote.run(request(), plan: await remote.plan(request()))
        #expect(fallback.translation?.results.first(where: { $0.service.isAI })?.service.isAI == true)
        #expect(fallback.translation?.results.first(where: { $0.service.isAI })?.completedText == "[zh-Hans] Hello world")
        #expect(fallback.note == nil && fallback.action(for: .commandR) != nil)
        let asked = request(options: ["engine": "ai"])
        let chosen = try await translate.run(asked, plan: await translate.plan(asked))
        #expect(chosen.sourceIsAI && chosen.note == nil, "the user asked for the AI")
    }

    @Test func withoutAModelTheAICannotStepIn() async {
        let (translate, _) = plugin(local: false, ai: nil)
        let output = try? await translate.run(request(), plan: await translate.plan(request()))
        if case let .failed(failure) = output?.translation?.results.first(where: { $0.service.isAI })?.state {
            #expect(failure.message == L("ask.plugin.translate.noModel") && failure.recovery == .configure)
        } else { Issue.record("Missing model row") }
    }

    @Test func tabStepsTheTarget() async {
        let (translate, _) = plugin()
        let plan = await translate.plan(request())
        #expect(translate.nextOptions(after: plan, request: request(), step: 1) == ["target": "ja"])
        let alone = AskPluginPlan(mode: .live, title: "", values: ["target": "zh-Hans", "source": "zh-Hans"])
        #expect(translate.nextOptions(after: alone, request: request(), step: 1) == ["target": "en"])
    }
}

@Suite("Ask translation engines")
struct AskTranslationEngineTests {
    @Test func theAIGetsATranslatorPromptAndReturnsOnlyText() async throws {
        let service = AskTestLLMService()
        service.answer = "  Bonjour le monde \n"
        let engine = AskAITranslationEngine(service: service) { "m" }
        #expect(await engine.canTranslate(from: nil, to: "fr"))
        #expect(try await engine.translate("Hello world", from: "en", to: "fr") == "Bonjour le monde")
        #expect(service.prompts.first?.system.contains("into French") == true)
        #expect(service.prompts.first?.user == "Hello world")
        #expect(engine.modelName() == "m")
        service.answer = "   "
        await #expect(throws: AskPluginFailure.self) { try await engine.translate("Hi", from: nil, to: "fr") }
    }

    @Test func onDeviceNeedsAKnownSource() async {
        let engine = AskOnDeviceTranslationEngine()
        #expect(await engine.canTranslate(from: nil, to: "en") == false)
        await #expect(throws: AskPluginFailure.self) { try await engine.translate("Hi", from: nil, to: "en") }
    }
}
