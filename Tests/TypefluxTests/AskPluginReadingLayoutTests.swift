import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Launcher reading results", .serialized, .exclusiveUIState)
@MainActor
struct AskPluginReadingLayoutTests {
    private let plan = AskPluginPlan(mode: .live, title: "Screenshot text")
    private var longText: String { (1...52).map { "Line \($0): Read the screenshot text in the launcher." }.joined(separator: "\n") }

    private func output(_ text: String) -> AskPluginOutput {
        .init(body: text, original: "Original text", meta: [.init(text: "52 lines")], source: "On this Mac",
              actions: [.init(kind: .copy(text), title: "Copy", symbol: "doc.on.doc", shortcut: .enter)])
    }

    private func display(_ output: AskPluginOutput) -> AskPluginDisplay {
        .init(title: plan.title, symbol: "text.viewfinder", phase: .done(plan, output))
    }

    @Test func markdownAndStreamingShareTheReadingLayoutWhileSingleEntriesRemainLists() throws {
        var markdown = output(longText)
        markdown.markdown = true
        var streaming = display(markdown)
        streaming.phase = .running(plan)
        streaming.previous = output("Previous result")
        streaming.partial = markdown
        #expect(AskPluginResultsView.presentedOutput(streaming) == markdown)
        #expect(!AskPluginResultsView.showsSection(for: streaming))
        #expect(!AskPluginResultsView.showsSection(for: display(markdown)))
        streaming.hint = AskScreenshotTextPlugin.keywords[0]
        #expect(AskPluginResultsView.showsSection(for: streaming))
        var entry = output("")
        entry.items = [.init(id: "app", title: "Finder")]
        #expect(!AskPluginResultsView.isReadingOutput(entry))
        #expect(AskPluginResultsView.showsSection(for: display(entry)))
        var dictionary = output("word")
        dictionary.wordCard = AskWordCard(headword: "word", translation: "词")
        #expect(!AskPluginResultsView.isReadingOutput(dictionary))
        var translation = output(longText)
        translation.translation = .init(results: [.init(service: .device, name: "Device", state: .done(longText))],
                                        source: "en", target: "zh-Hans", interface: .english,
                                        submitted: true, isLookup: false)
        #expect(!AskPluginResultsView.isReadingOutput(translation))
        #expect(!AskPluginResultsView.showsSection(for: display(translation)))
    }

}
