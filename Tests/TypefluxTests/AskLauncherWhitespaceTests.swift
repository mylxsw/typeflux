import Testing
@testable import Typeflux

@Suite("Launcher whitespace", .exclusiveUIState)
@MainActor
struct AskLauncherWhitespaceTests {

    @Test func whitespaceDoesNotKeepStaleCapturedContext() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        await fixture.model.prepareLauncher()
        let captures = fixture.capture.calls
        fixture.model.launcherDraft.text = " \t\n "
        await fixture.model.prepareLauncher()
        #expect(fixture.capture.calls == captures + 1)
        #expect(!fixture.model.launcherContextRestored)
        #expect(fixture.model.launcherDraft.text == " \t\n ")
    }

    @Test func cachedLauncherInputIsNeverRestored() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        await fixture.model.prepareLauncher()
        let captures = fixture.capture.calls
        try await fixture.cache.saveDraft(.init(text: "Saved question"), key: "launcher", owner: "owner")
        fixture.model.launcherDraft.text = " \t\n "
        await fixture.model.prepareLauncher()
        #expect(fixture.model.launcherDraft.text == " \t\n ")
        #expect(!fixture.model.launcherContextRestored)
        #expect(fixture.capture.calls == captures + 1)
    }
}
