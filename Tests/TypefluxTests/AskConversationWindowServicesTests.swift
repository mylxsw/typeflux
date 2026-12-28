import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct AskConversationWindowServicesTests {
    @Test func restoresSavedInputWithoutOverwritingNewerEdits() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let draft = AskDraft(text: "Restore automatically")
        fixture.model.owner = fixture.sessionState.owner
        try await fixture.cache.saveDraft(draft, key: "saved-chat:test", owner: fixture.sessionState.owner)
        await fixture.model.restoreSavedChatDraftIfNeeded()
        #expect(fixture.model.draft.text == draft.text)
        #expect(fixture.model.activeChatDraftID == "saved-chat:test")
        #expect(await fixture.api.sends.isEmpty)
        fixture.model.draft.text = "Newer edits"
        await fixture.model.restoreSavedChatDraftIfNeeded()
        #expect(fixture.model.draft.text == "Newer edits")
    }
}
