import Foundation
import Testing
@testable import Typeflux

@Suite("Ask reference pills", .serialized, .exclusiveUIState)
@MainActor
struct AskReferenceChipTests {
    private func reference(_ text: String = "A selected sentence", question: String = "") -> AskReference {
        AskReference(messageId: "source", text: text, question: question)
    }

    @Test func previewDropsSelectionDebris() {
        // A selection that starts mid-sentence keeps its leading comma.
        #expect(AskReference.preview("，内容是你问 Grok 帮你找") == "内容是你问 Grok 帮你找")
        // Rendered list markers, blank lines and tabs collapse into one line.
        #expect(AskReference.preview("\n3.\t右侧主对话区：是你和 Grok 的对话") == "右侧主对话区：是你和 Grok 的对话")
        #expect(AskReference.preview("课程大纲，但没有逐字稿。\n• 提供了一些建议。") == "课程大纲，但没有逐字稿。 提供了一些建议。")
        #expect(AskReference.preview("- first\n  * second\n> quoted") == "first second quoted")
        #expect(AskReference.preview("1) one\n2、two") == "one two")
        // Trailing separators go; sentence-ending punctuation stays.
        #expect(AskReference.preview("大意是：") == "大意是")
        #expect(AskReference.preview("Why not?") == "Why not?")
        #expect(AskReference.preview("Line one\n\n\nLine   two") == "Line one Line two")
        // Numbers that are content, not markers, survive.
        #expect(AskReference.preview("2026 was a year") == "2026 was a year")
        // Text made only of punctuation still shows something.
        #expect(AskReference.preview("  …  ") == "…")
        #expect(AskReference.preview("") == "")
        #expect(reference("，hello").preview == "hello")
    }

    @Test func intentFollowsTheQuestion() {
        #expect(reference(question: " \n").intent == .quote)
        #expect(reference(question: AskSelectionAction.explain.question).intent == .explain)
        #expect(reference(question: AskSelectionAction.translate.question + "\n").intent == .translate)
        #expect(reference(question: " Why? ").intent == .question("Why?"))

        #expect(AskReference.Intent.quote.label == nil)
        #expect(AskReference.Intent.explain.label == AskSelectionAction.explain.title)
        #expect(AskReference.Intent.translate.label == AskSelectionAction.translate.title)
        #expect(AskReference.Intent.question("Why?").label == "Why?")

    }

    @Test func typedQuestionPillsShowOnlyTheQuestion() {
        #expect(AskReferenceChip.showsExcerpt(.quote))
        #expect(AskReferenceChip.showsExcerpt(.explain))
        #expect(AskReferenceChip.showsExcerpt(.translate))
        #expect(!AskReferenceChip.showsExcerpt(.question("Why?")))
    }

    @Test func dismissKeepsOnlyRealEditsWithinBudget() {
        let original = reference("abc")
        var edited = original
        edited.question = "Why?"
        #expect(AskReferenceEditor.keepsOnDismiss(edited, original: original, budget: 100))
        #expect(!AskReferenceEditor.keepsOnDismiss(original, original: original, budget: 100))
        #expect(!AskReferenceEditor.keepsOnDismiss(edited, original: nil, budget: 100))
        #expect(!AskReferenceEditor.keepsOnDismiss(edited, original: original, budget: 5))
    }

    @Test func accessibilityLabelNamesIntentAndExcerpt() {
        #expect(AskReferenceChip.accessibilityLabel(reference("，text")) == L("ask.references.source") + ": text")
        #expect(AskReferenceChip.accessibilityLabel(reference("text", question: "Why?")) == "Why?: text")
    }

    @Test func placeholderCountsTheQuotes() {
        #expect(AskReferenceStrip.placeholder(count: 0) == nil)
        #expect(AskReferenceStrip.placeholder(count: -2) == nil)
        #expect(AskReferenceStrip.placeholder(count: 1) == L("ask.references.placeholder.one"))
        let many = AskReferenceStrip.placeholder(count: 3)
        #expect(many == L("ask.references.placeholder.many", 3))
        #expect(many?.contains("3") == true)
    }

    @Test func removingAndReplacingKeepTheDraftConsistent() {
        let first = reference("one")
        let second = reference("two")
        #expect(AskReferenceStrip.removing(first.id, from: [first, second]) == [second])
        // Removing the last quote returns the draft to "no quotes".
        #expect(AskReferenceStrip.removing(second.id, from: [second]) == nil)
        #expect(AskReferenceStrip.removing("missing", from: nil) == nil)
        #expect(AskReferenceStrip.removing("missing", from: [first]) == [first])

        var edited = second
        edited.question = "Why?"
        #expect(AskReferenceStrip.replacing(edited, in: [first, second]) == [first, edited])
        #expect(AskReferenceStrip.replacing(edited, in: [first]) == [first])
        #expect(AskReferenceStrip.replacing(edited, in: nil) == nil)
    }

    @Test func budgetLeavesRoomForTheOtherQuotes() {
        let edited = reference("abc", question: "d")
        let other = reference("解释", question: "xy")
        #expect(AskReferenceStrip.byteBudget(for: edited, in: [edited, other], total: 100) == 100 - 8)
        #expect(AskReferenceStrip.byteBudget(for: edited, in: [edited], total: 100) == 100)
        #expect(AskReferenceStrip.byteBudget(for: edited, in: nil) == 64000)
    }

    @Test func newCopyExistsInEveryLanguage() throws {
        let plain = ["ask.references.placeholder.one", "ask.references.clear", "ask.references.collapse",
                     "ask.references.remove", "ask.references.locate", "ask.references.saveHint",
                     "ask.references.closeHint", "ask.references.optional", "ask.quote"]
        let formatted = ["ask.references.placeholder.many": 1, "ask.references.showAll": 1,
                         "ask.references.position": 2]
        for language in AppLanguage.allCases {
            let path = try #require(language.bundleLocalizationCandidates.compactMap {
                Bundle.module.path(forResource: $0, ofType: "lproj")
            }.first)
            let bundle = try #require(Bundle(path: path))
            for key in plain {
                let value = bundle.localizedString(forKey: key, value: nil, table: nil)
                #expect(value != key, "\(key) missing in \(language.rawValue)")
            }
            for (key, count) in formatted {
                let value = bundle.localizedString(forKey: key, value: nil, table: nil)
                #expect(value != key, "\(key) missing in \(language.rawValue)")
                #expect(value.components(separatedBy: "%d").count - 1 == count, "\(key) in \(language.rawValue)")
            }
        }
    }
}
