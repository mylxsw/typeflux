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
}
