import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask selected references", .serialized, .exclusiveUIState)
@MainActor
struct AskReferenceTests {
    private func reference(question: String = "Why?") -> AskReference {
        AskReference(messageId: UUID().uuidString, text: "A selected sentence 🦆", question: question)
    }

    @Test func optionalQuestionAndMainQuestionControlSending() {
        var draft = AskDraft.followUp
        draft.references = [reference(question: " \n")]
        #expect(!draft.canSend)
        draft.text = "Explain both"
        #expect(draft.canSend)
        draft.text = ""
        draft.references?.append(reference())
        #expect(draft.canSend)
        let request = draft.request(deviceId: "device", tools: [])
        #expect(request.text.isEmpty)
        #expect(request.references == draft.references)
        #expect(request.selection == nil)
    }

    @Test func preservesDraftAndWireFormatWithoutChangingLegacyData() async throws {
        let f = try AskTestFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        var draft = AskDraft.followUp
        draft.references = [reference(), reference(question: "")]
        try await f.cache.saveDraft(draft, key: "chat", owner: "owner")
        #expect(try await f.cache.draft(key: "chat", owner: "owner") == draft)
        let data = try AskCoding.encoder().encode(draft.request(deviceId: "device", tools: []))
        #expect(String(decoding: data, as: UTF8.self).contains("message_id"))
        #expect(try AskCoding.decoder().decode(AskSendRequest.self, from: data).references == draft.references)
        let legacy = Data(#"{"text":"hello","include_screenshot":false}"#.utf8)
        #expect(try AskCoding.decoder().decode(AskDraft.self, from: legacy).references == nil)
        let oldMessage = Data(#"{"id":"old","role":"user","text":"hello","created_at":"2026-09-30T00:00:00Z"}"#.utf8)
        #expect(try AskCoding.decoder().decode(AskMessage.self, from: oldMessage).references == nil)
    }

    @Test func limitsCountAndUTF8SizeWithoutDroppingDraft() throws {
        let f = try AskTestFixture()
        for _ in 0..<32 { f.model.addReference(reference()) }
        #expect(f.model.draft.references?.count == 32)
        f.model.addReference(reference())
        #expect(f.model.draft.references?.count == 32)
        #expect(f.model.error != nil)
        var draft = AskDraft.followUp
        draft.references = [AskReference(messageId: "source", text: String(repeating: "中", count: 21333))]
        #expect(draft.referencesWithinLimit)
        draft.references?[0].question = "ab"
        #expect(!draft.referencesWithinLimit)
        #expect(AskDraft.followUp.referencesWithinLimit)
    }

    @Test func usageOnlySnapshotKeepsOptimisticReferences() {
        let ref = reference()
        let message = AskMessage(id: UUID().uuidString, role: "user", text: "", createdAt: Date(), references: [ref])
        let optimistic = AskConversation(id: UUID().uuidString, title: "Test", revision: 3, updatedAt: Date(), messages: [message])
        var incoming = optimistic
        incoming.messages = []
        incoming.usage = AskConversationUsage(version: 2, since: Date(), historicalGap: false, total: AskUsageTotals(), runs: [:])
        let reconciled = optimistic.reconciling(incoming, preservingEqualRevisionContent: true)
        #expect(reconciled.messages == [message])
        #expect(reconciled.usage == incoming.usage)
        incoming.revision = 4
        #expect(optimistic.reconciling(incoming, preservingEqualRevisionContent: true).messages.isEmpty)
    }

    @Test func submissionAndRetryKeepReferences() async throws {
        let f = try AskTestFixture()
        f.model.draft.text = "Initial question"
        f.model.submitDraft()
        try await f.wait { !f.model.isBusy }
        let source = try #require(f.model.selected?.messages.last)
        let ref = AskReference(messageId: source.id, text: "the answer", question: "Explain this")
        f.model.addReference(ref)
        #expect(f.model.canSend)
        await f.api.setFailSend(true)
        f.model.submitDraft()
        try await f.wait { !f.model.isBusy }
        #expect(f.model.selected?.messages.last?.references == [ref])
        #expect(f.model.draft.references == nil)
        await f.api.setFailSend(false)
        f.model.resume()
        try await f.wait { !f.model.isBusy }
        #expect(await f.api.sends.last?.references == [ref])
        #expect(f.model.selected?.messages.dropLast().last?.references == [ref])
        f.model.resetSession()
    }

    @Test func selectionActionsCarryDistinctTitlesAndQuestions() {
        #expect(AskSelectionAction.standard.count == 4)
        #expect(AskSelectionAction.allCases.count == 5)
        let titles = AskSelectionAction.allCases.map(\.title)
        #expect(Set(titles).count == titles.count)
        // A missing table entry makes L() echo the key, so guard against that.
        #expect(AskSelectionAction.allCases.allSatisfy { !$0.title.isEmpty && !$0.title.hasPrefix("ask.") })
        #expect(!AskSelectionAction.explain.question.hasPrefix("ask."))
        #expect(!AskSelectionAction.translate.question.hasPrefix("ask."))
        #expect(AskSelectionAction.explain.question == L("ask.references.explain"))
        #expect(AskSelectionAction.translate.question == L("ask.references.translate"))
        #expect(AskSelectionAction.ask.question.isEmpty)
        #expect(AskSelectionAction.copy.question.isEmpty)
        #expect(AskSelectionAction.allCases.allSatisfy { !$0.systemImage.isEmpty })
    }
}
