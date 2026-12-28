import AppKit
import SwiftUI
import Foundation
import Testing
@testable import Typeflux

@Suite("Ask usage detail loading", .exclusiveUIState)
@MainActor
struct AskUsageDetailsTests {
    private func item(_ id: String) -> AskUsageInvocation {
        .init(id: id, runId: "run", modelRef: "cloud:default", purpose: "answer", createdAt: Date(timeIntervalSince1970: 0),
              source: "provider", status: "confirmed", version: 1)
    }

    @Test func imageReceiptPreservesCreditsWithoutTextTokens() async throws {
        let raw = Data(#"{"items":[{"id":"image","run_id":"run","model_ref":"cloud:image","purpose":"image_generate","created_at":"2026-11-17T00:00:00Z","source":"provider","status":"confirmed","microcredits":100000000000,"unit_scale":10000,"version":3}]}"#.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        let page = try decoder.decode(AskUsagePage.self, from: raw)
        let details = AskUsageDetails()
        await details.load(key: "image/run", hasRecords: true, reset: true) { _ in page }
        let receipt = try #require(details.items.first)
        #expect(receipt.purpose == "image_generate" && receipt.tokens == nil)
        #expect(receipt.tokenUsageText == "—")
        let totals = AskUsageTotals(microcredits: receipt.microcredits ?? 0, calls: 1,
                                    unitScale: receipt.unitScale)
        #expect(totals.creditsText == "10")
    }

    @Test func refreshKeepsLoadedPagesAndTokenLabelsAfterChargesPost() async {
        let details = AskUsageDetails()
        var pending = item("a")
        pending.status = "pending"
        pending.tokens = .init(promptTokens: 15, completionTokens: 5, totalTokens: 20)
        #expect(pending.tokenUsageText == "20 tokens")
        var unknown = pending
        unknown.tokens = nil
        #expect(unknown.tokenUsageText == "—")
        await details.load(key: "c", hasRecords: true, reset: true) { _ in
            .init(items: [pending], nextCursor: 2)
        }
        await details.load(key: "c", hasRecords: true, reset: false) { _ in
            .init(items: [item("b")], nextCursor: nil)
        }
        let before = details.items
        await details.load(key: "c", hasRecords: true, reset: true) { cursor in
            #expect(details.items == before)
            var posted = pending
            posted.status = "confirmed"
            posted.microcredits = 1_000_000
            return cursor == nil ? .init(items: [item("b")], nextCursor: 1) : .init(items: [posted], nextCursor: nil)
        }
        #expect(details.items.map(\.id) == ["a", "b"])
        #expect(details.items.first?.tokenUsageText == "20 tokens")
        #expect(details.items.first?.microcredits == 1_000_000)
        let posted = details.items
        await details.load(key: "c", hasRecords: true, reset: true) { _ in throw URLError(.notConnectedToInternet) }
        #expect(details.items == posted && !details.loadError)
    }

    @Test func externalAndPartialTokenReportsKeepTheirUnits() {
        var call = item("custom")
        call.status = "external"
        call.tokens = .init(promptTokens: 15, completionTokens: 5, totalTokens: 20)
        #expect(call.tokenUsageText == "20 tokens")
        call.source = "estimated"
        #expect(call.tokenUsageText == "≈20 tokens")
        call.tokens?.incomplete = true
        #expect(call.tokenUsageText == "≥20 tokens")
    }

    @Test func noRecordsIsAnEmptyStateWithoutARequest() async {
        let details = AskUsageDetails()
        var calls = 0
        await details.load(key: "new", hasRecords: false, reset: true) { _ in
            calls += 1
            throw AskLocalError.message("Must not request")
        }
        #expect(calls == 0 && details.items.isEmpty && !details.loading && !details.loadError)
        #expect(details.cursor == nil)
    }

    @Test func failureRetryAndPagingPreserveScopeAndDeduplicate() async {
        let details = AskUsageDetails()
        await details.load(key: "c/run/1", hasRecords: true, reset: true) { cursor in
            #expect(cursor == nil)
            throw AskLocalError.message("Offline")
        }
        #expect(details.loadError && !details.loading)
        await details.load(key: "c/run/1", hasRecords: true, reset: false) { cursor in
            #expect(cursor == nil)
            return AskUsagePage(items: [item("a"), item("a")], nextCursor: 42)
        }
        #expect(!details.loadError && details.items.map(\.id) == ["a"])
        await details.load(key: "c/run/1", hasRecords: true, reset: false) { cursor in
            #expect(cursor == 42)
            return AskUsagePage(items: [item("a"), item("b")], nextCursor: nil)
        }
        #expect(details.items.map(\.id) == ["a", "b"] && details.cursor == nil)
        await details.load(key: "other/all/1", hasRecords: true, reset: false) { cursor in
            #expect(cursor == nil)
            return AskUsagePage(items: [item("other")], nextCursor: nil)
        }
        #expect(details.items.map(\.id) == ["other"])
    }

    @Test(arguments: [false, true])
    func lateResponseOrErrorCannotRestoreTheDeletedConversation(fail: Bool) async {
        let details = AskUsageDetails()
        var continuation: CheckedContinuation<Void, Never>?
        let old = Task {
            await details.load(key: "old/run", hasRecords: true, reset: true) { _ in
                await withCheckedContinuation { continuation = $0 }
                if fail { throw AskLocalError.message("Late error") }
                return AskUsagePage(items: [item("old")], nextCursor: 42)
            }
        }
        while continuation == nil { await Task.yield() }
        var duplicateRequests = 0
        await details.load(key: "old/run", hasRecords: true, reset: false) { _ in
            duplicateRequests += 1
            return AskUsagePage(items: [], nextCursor: nil)
        }
        #expect(duplicateRequests == 0)
        await details.load(key: "new", hasRecords: false, reset: true) { _ in
            return AskUsagePage(items: [], nextCursor: nil)
        }
        continuation?.resume()
        await old.value
        #expect(details.items.isEmpty && details.cursor == nil && !details.loading && !details.loadError)
    }

    @Test(arguments: [false, true])
    func cancellationNeverBecomesALoadFailure(throwing: Bool) async {
        let details = AskUsageDetails()
        let task = Task {
            await details.load(key: "c", hasRecords: true, reset: true) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                if throwing { throw CancellationError() }
                return AskUsagePage(items: [item("ignored")], nextCursor: 42)
            }
        }
        await task.value
        #expect(details.items.isEmpty && !details.loading && !details.loadError)
    }

    @Test func recordDetectionDistinguishesDraftsFromRunsAndHistoricalUsage() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        #expect(!fixture.model.hasUsageRecords)
        var value = AskConversation(id: "c", title: "Empty", revision: 1, updatedAt: Date(), messages: [])
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        #expect(!fixture.model.hasUsageRecords)
        value.usage = .init(version: 1, since: Date(), historicalGap: false, total: .init(), runs: [:])
        value.revision += 1
        await fixture.api.seed(value)
        await fixture.model.select(value.id, reload: true)
        #expect(!fixture.model.hasUsageRecords)
        value.usage = .init(version: 1, since: Date(), historicalGap: false, total: .init(calls: 1), runs: [:])
        value.revision += 1
        await fixture.api.seed(value)
        await fixture.model.select(value.id, reload: true)
        #expect(fixture.model.hasUsageRecords)
        value.usage = nil
        var message = AskMessage(id: "answer", role: "assistant", text: "Answer", createdAt: Date())
        message.runId = "old-run"
        value.messages = [message]; value.revision += 1
        await fixture.api.seed(value)
        await fixture.model.select(value.id, reload: true)
        #expect(fixture.model.hasUsageRecords)
    }

    @Test func savedUnknownContextResolvesFromCatalogAndModelSwitchClearsStaleCapacity() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let known = RegisteredModel(id: "gpt-4o", name: "Known", reference: "custom:known")
        let unknown = RegisteredModel(id: "coding/auto", name: "Auto", reference: "custom:auto")
        try fixture.model.modelLibrary.addModels([known, unknown], providerID: "custom")
        #expect(AskModelChoices.caption(known) != nil)
        #expect(AskModelChoices.caption(unknown) == nil)
        var value = AskConversation(id: "context-fallback", title: "Saved", revision: 1, updatedAt: Date(), messages: [])
        value.modelRef = known.reference
        value.contextUsage = .init(modelRef: known.reference, inputTokens: 14_000, outputReserve: 4096,
            capacity: nil, summarized: false)
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        #expect(fixture.model.usageContext?.capacity == 128_000)
        #expect(fixture.model.usageContext?.remaining == 114_000)
        fixture.model.draft.modelRef = unknown.reference
        #expect(fixture.model.usageContext == nil)
        fixture.model.draft.modelRef = known.reference
        value.contextUsage?.capacity = 32_000
        value.revision += 1
        await fixture.api.seed(value)
        await fixture.model.select(value.id, reload: true)
        #expect(fixture.model.usageContext?.capacity == 32_000)
        value.contextUsage?.estimated = true
        value.contextUsage?.privateImageEstimate = .init(images: 2, textTokens: 10_000)
        value.revision += 1
        await fixture.api.seed(value)
        await fixture.model.select(value.id, reload: true)
        #expect(fixture.model.usageContext?.inputTokens == 12_210)
        value.contextUsage?.estimated = false
        value.contextUsage?.inputTokens = 9430
        value.revision += 1
        await fixture.api.seed(value)
        await fixture.model.select(value.id, reload: true)
        #expect(fixture.model.usageContext?.inputTokens == 9430)
        fixture.model.draft.modelRef = "custom:removed"
        #expect(fixture.model.usageContext?.capacity == nil)
    }

}
