import AppKit
import Foundation
import Testing
@testable import Typeflux

@Suite("AI prompt results", .serialized, .exclusiveUIState)
@MainActor
struct AskNotesRenderTests {
    static let markdown = """
    比较优势（Comparative Advantage）是经济学里解释**“为什么贸易对双方都有好处”**的核心概念。

    **关键点：**
    - 比较的不是“谁绝对更强”，而是“谁放弃的代价更小”（机会成本）。
    - 只要两边的机会成本不同，分工 + 交换就能让总产出变多。

    > 绝对优势看效率高低，比较优势看机会成本高低。
    """

    @Test func streamingPromptResultProvidesRunningHintAndOpenShortcut() async throws {
        let plugin = AskPromptPlugin(generator: nil, modelName: { "gpt-5-mini" }, savesNotes: true)
        let request = AskPluginRequest(text: "比较优势（Comparative Advantage）", origin: .selection,
                                       keyword: AskPromptPlugin.keywords[2], options: AskPromptPlugin.keywords[2].options,
                                       interfaceLanguage: .simplifiedChinese)
        let plan = await plugin.plan(request)
        let generator = AskTestTextGenerator()
        generator.pieces = [Self.markdown]
        let output = try await AskPromptPlugin(generator: generator, modelName: { "gpt-5-mini" }, savesNotes: true)
            .run(request, plan: plan).noteSaving(true)
        let streaming = AskPluginDisplay(title: plugin.title, symbol: plugin.symbol, phase: .running(plan),
                                         partial: output.noteSaving(false), savesNoteWhenDone: true)
        #expect(AskPluginResultsView.hint(for: streaming) == L("ask.plugin.hint.running"))
        #expect(AskPluginResultsView.key(.commandO) == "⌘O")
    }

    @Test func noteDatesDistinguishRecentAndOldEntries() {
        let recent = Date(timeIntervalSince1970: 86400 * 40)
        let old = Date(timeIntervalSince1970: 0)
        #expect(AskNotesListRow.shortDate(old, now: recent) != AskNotesListRow.shortDate(recent, now: recent))
    }

    @Test func onlyMarkdownTasksReceiveInteractiveCheckboxLinks() async throws {
        let markdown = "Literal ☐ glyph\n\n```\n☑ code\n```\n\n- [ ] first\n- [x] second"
        let rendered = AskNoteReaderText.attributed(markdown, highlight: "first")
        var links: [String] = []
        rendered.enumerateAttribute(.link, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
            if let url = value as? URL { links.append(url.absoluteString) }
            else if let value = value as? String { links.append(value) }
        }
        #expect(links == ["typeflux-task://0", "typeflux-task://1"])
        let text = rendered.string as NSString
        let literal = text.range(of: "☐")
        #expect(rendered.attribute(.link, at: literal.location, effectiveRange: nil) == nil)
    }

}
