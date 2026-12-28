import AppKit
import Testing
@testable import Typeflux

/// The expanded launcher keeps one height and its primary button does not
/// flicker while a search catches up.
@Suite("Launcher fixed height and steady controls", .serialized, .exclusiveUIState)
@MainActor
struct AskLauncherFixedHeightTests {
    @Test func `a pending search only waits and never reads as unavailable`() throws {
        let results = try #require(AskQuickResults.search("json", sources: .init(entries: [
            AskLauncherSearchEntry(keyword: .init(keyword: "js", pluginID: "json"), title: "JSON Tools",
                                   detail: "", symbol: "curlybraces")
        ])))
        let chat = AskLauncherPrimaryAction(mode: .askAI)
        let pending = AskLauncherPrimaryAction.quickResult(results, pending: true, chat: chat)
        #expect(!pending.enabled && pending.waiting, "a search catching up is drawn as ready")
        let ready = AskLauncherPrimaryAction.quickResult(results, pending: false, chat: chat)
        #expect(ready.enabled && !ready.waiting)
        let reason = L("ask.launcher.action.input")
        let unavailable = AskLauncherPrimaryAction.confirm("Run", enabled: false, reason: reason)
        #expect(!unavailable.waiting, "missing input is a real disabled state")
    }

    @Test func `keyboard selection can open a result beyond the initial rows`() async throws {
        let entries = (0 ..< 24).map { ("/Users/test/r/report-\($0).pdf", AskFileRecord.Kind.file, Double($0)) }
        let host = AskQuickResultsInteractionTests.FileHost(AskTestFileIndex(entries))
        let launcher = try await AskQuickResultsInteractionTests.Launcher(text: "report") { host.install(in: $0) }
        defer { launcher.close() }
        launcher.window.setContentSize(NSSize(width: AskMetrics.launcherWidth, height: AskLauncherWindowMode.expandedHeight))
        try await Task.sleep(for: .milliseconds(100))
        let view = try #require(launcher.window.contentView)
        view.layoutSubtreeIfNeeded()

        func resultScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, (scroll.documentView?.bounds.height ?? 0) > 600 { return scroll }
            return view.subviews.lazy.compactMap(resultScroll(in:)).first
        }
        let scroll = try #require(resultScroll(in: view))


        let results = try #require(launcher.fixture.model.quickSearch.results)
        #expect(results.files.count == 20 && results.moreFiles)

        // Arrow navigation must reveal and open a file beyond the initial viewport.
        let target = try #require(results.rows.firstIndex(of: .file(12)))
        #expect(results.highlighted == 0, "The launcher starts on its first result")
        for _ in 0 ..< target { try await launcher.press(AskQuickResultsInteractionTests.down) }
        #expect(launcher.fixture.model.quickSearch.results?.highlightedRow == .file(12))
        #expect(scroll.contentView.bounds.minY > 0)
        try await launcher.press(AskQuickResultsInteractionTests.returnKey)
        #expect(host.urls == [results.files[12].url])
        #expect(launcher.dismissed == 1)
    }
}
