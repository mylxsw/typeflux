import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask redesign presentation", .exclusiveUIState)
@MainActor
struct AskPresentationTests {
    @Test func accountNamePrefersProfileNameThenEmailLocalPart() {
        #expect(AskPresentation.accountName(name: " Ada ", email: "ada@example.com") == "Ada")
        #expect(AskPresentation.accountName(name: "  ", email: "ada@example.com") == "ada")
        #expect(AskPresentation.accountName(name: nil, email: "ada@example.com") == "ada")
        #expect(AskPresentation.accountName(name: nil, email: nil) == nil)
        #expect(AskPresentation.accountName(name: nil, email: "@example.com") == nil)
    }

    private func summary(_ title: String) -> AskConversationSummary {
        AskConversationSummary(id: UUID().uuidString, title: title, updatedAt: Date())
    }

    @Test func historySearchMatchesTitlesCaseInsensitively() {
        let items = [summary("Swift concurrency"), summary("会议纪要整理"), summary("Screen error")]
        #expect(AskPresentation.filterHistory(items, query: "  ").count == 3)
        #expect(AskPresentation.filterHistory(items, query: "swift").map(\.title) == ["Swift concurrency"])
        #expect(AskPresentation.filterHistory(items, query: "纪要").map(\.title) == ["会议纪要整理"])
        #expect(AskPresentation.filterHistory(items, query: "nothing").isEmpty)
    }

    @Test func selectionChipCountsVisibleLines() {
        #expect(AskPresentation.lineCount("") == 0)
        #expect(AskPresentation.lineCount("one") == 1)
        #expect(AskPresentation.lineCount("one\ntwo\nthree") == 3)
        // A trailing newline still ends a line the user can see.
        #expect(AskPresentation.lineCount("one\n") == 2)
    }

    @Test func toolStateFollowsTheToolResult() {
        let pending: AskMessage? = nil
        let ok = AskMessage(id: "1", role: "tool", text: "done", isError: false, createdAt: Date())
        let bad = AskMessage(id: "2", role: "tool", text: "boom", isError: true, createdAt: Date())
        #expect(AskPresentation.toolState(result: pending) == .running)
        #expect(AskPresentation.toolState(result: ok) == .done)
        #expect(AskPresentation.toolState(result: bad) == .failed)
        #expect(AskPresentation.toolStatusText(result: pending) == L("ask.tool.running"))
        #expect(AskPresentation.toolStatusText(result: ok) == L("ask.tool.done"))
        #expect(AskPresentation.toolStatusText(result: bad) == L("ask.tool.failed"))
        #expect(AskActivityState.failed.needsAttention)
        #expect(AskActivityState.attention.needsAttention)
        #expect(!AskActivityState.running.needsAttention)
        #expect(!AskActivityState.done.needsAttention)
    }

    @Test func quotingAppendsWithoutLosingAnUnfinishedDraft() {
        let quoted = AskPresentation.quote(existing: "", quoting: "first\nsecond")
        #expect(quoted == "> first\n> second\n\n")
        let appended = AskPresentation.quote(existing: "my question", quoting: "answer")
        #expect(appended.hasPrefix("my question\n\n> answer"))
        let clipped = AskPresentation.quote(existing: "", quoting: (1...10).map(String.init).joined(separator: "\n"), limit: 3)
        #expect(clipped == "> 1\n> 2\n> 3\n> …\n\n")
    }

}

@Suite("Ask redesign layout", .serialized, .exclusiveUIState)
@MainActor
struct AskRedesignLayoutTests {
    private func pixel(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> NSColor {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        return try #require(bitmap.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB))
    }

    private func render<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name) async throws -> NSBitmapImageRep {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: appearance)
        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(120))
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return bitmap
    }
}

@Suite("Ask redesign fidelity helpers", .exclusiveUIState)
@MainActor
struct AskRedesignFidelityTests {
}

@Suite("Ask design polish helpers", .exclusiveUIState)
@MainActor
struct AskDesignPolishTests {


    @Test func modelCaptionUsesCompactCounts() {
        var model = RegisteredModel(id: "m", name: "Model")
        #expect(AskModelChoices.caption(model) == nil)
        model.contextWindowTokens = 204_800
        #expect(AskModelChoices.caption(model) == nil)
        model.maxOutputTokens = 16_384
        let caption = AskModelChoices.caption(model) ?? ""
        #expect(caption.contains(AccountUsageDisplayFormatter.count(204_800)))
        #expect(caption.contains(AccountUsageDisplayFormatter.count(16_384)))
        #expect(!caption.contains("204800"))
    }

    @Test func everyReasoningLevelHasItsOwnCaption() {
        let captions = AskReasoningEffort.allCases.map(\.caption)
        #expect(captions.allSatisfy { !$0.isEmpty && !$0.hasPrefix("ask.") })
        #expect(Set(captions).count == captions.count)
    }

}
