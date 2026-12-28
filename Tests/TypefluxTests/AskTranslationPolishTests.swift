import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Translation result polish", .exclusiveUIState)
@MainActor
struct AskTranslationPolishTests {
    var card: AskWordCard {
        AskWordCard(headword: "serendipity", translation: "机缘巧合；意外之喜",
                    phonetics: [.init(label: "UK", text: "/ˌserənˈdɪpəti/"),
                                .init(label: "US", text: "/ˌserənˈdɪpəti/")],
                    senses: [.init(pos: "n.", meanings: ["意外发现珍奇事物的本领", "机缘巧合；意外之喜"])],
                    forms: [.init(label: "复数", value: "serendipities")],
                    examples: [.init(source: "It was pure **serendipity** that we met.", target: "我们相遇纯属机缘巧合。"),
                               .init(source: "Many discoveries come from **serendipity**.", target: "许多发现源于意外的好运。"),
                               .init(source: "A little **serendipity** changed everything.", target: "一点机缘巧合改变了一切。")],
                    synonyms: ["luck", "chance", "fluke", "good fortune"])
    }

    @Test func `collapse defaults and bilingual copy handle every result state`() {
        let states: [AskTranslationResult.State] = [.loading, .streaming("partial"), .done("译文"),
                                                    .done("机缘巧合", card), .failed(.init(message: "", recovery: .none))]
        for state in states {
            let result = AskTranslationResult(service: .ai(), name: "AI", state: state)
            #expect(!result.isCollapsed(preference: 0, lookup: true))
            #expect(!result.isCollapsed(preference: 0, lookup: false))
            #expect(result.isCollapsed(preference: 1, lookup: false))
            #expect(!result.isCollapsed(preference: 2, lookup: true))
            #expect(!result.isCollapsed(preference: -1, lookup: true))
            #expect(result.copyBoth(original: "原文")?.kind == result.completedText.map { .copy("原文\n\n" + $0) })
        }
        #expect(AskWordCardView.visibleExamples(card, expanded: false).count == 2)
        #expect(AskWordCardView.visibleExamples(card, expanded: true).count == 3)
        #expect(AskWordCardView.visibleExamples(.init(headword: "empty"), expanded: false).isEmpty)
        #expect(AskWordCardView.contentHeight(card, expandedExamples: true) > AskWordCardView.contentHeight(card))
        var oversized = card
        oversized.examples += card.examples
        #expect(oversized.tidied().examples == card.examples)
    }

    @Test func `recovery and screenshot hints are concise in both required languages`() {
        let saved = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(saved) }
        for (language, message, hint) in [(AppLanguage.english, "No API key yet", "you can fix typos, then press ↩"),
                                          (.simplifiedChinese, "还没有填写密钥", "可改错字，再按 ↩")] {
            AppLocalization.shared.setLanguage(language)
            let failure = AskTranslationFailure.presenting(AskTranslationServiceError.notConfigured,
                                                           service: .provider(.google), source: "en", target: "zh-Hans",
                                                           interface: language)
            #expect(failure.message == message)
            #expect(failure.action(for: .provider(.google))?.kind == .configureTranslation(.google))
            #expect(failure.action(for: .provider(.google))?.title
                == (language == .english ? "Configure" : "去配置"))
            #expect(L("ask.translation.panel.screenshot.editHint") == hint)
            #expect(!L("ask.plugin.wordCard.moreExamples", 1).contains("%d"))
        }
    }
}

@MainActor
private final class WordCardFixture: ObservableObject {
    @Published var card: AskWordCard
    init(card: AskWordCard) {
        self.card = card
    }
}
