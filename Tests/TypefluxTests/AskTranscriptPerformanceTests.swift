import AppKit
import Combine
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Long transcript performance", .serialized, .exclusiveUIState)
@MainActor
struct AskTranscriptPerformanceTests {

    @Test func revisionCacheSkipsHistoryTraversalAndInvalidatesEveryInput() {
        let cache = AskActivityOutputCache()
        let messages = Self.messages(turns: 100, steps: 50)
        var traversals = 0
        func visible() -> [AskMessage] { traversals += 1; return messages.filter { $0.role != "tool" } }
        func results() -> [AskMessage] { traversals += 1; return messages.filter { $0.role == "tool" } }
        let initial = cache.prepare(conversationID: "a", revision: 1, messages: visible(), results: results(), changes: [:])
        let start = ContinuousClock.now
        for _ in 0..<1000 {
            _ = cache.prepare(conversationID: "a", revision: 1, messages: visible(), results: results(), changes: [:])
        }
        print("TRANSCRIPT_CACHE 1000 hits, \(messages.count) messages: \(start.duration(to: .now))")
        #expect(traversals == 2)
        #expect(cache.preparationCount == 1)
        let changed = cache.prepare(conversationID: "a", revision: 2, messages: visible() + [
            .init(id: "new", role: "user", text: "New question", createdAt: .distantPast)
        ], results: results(), changes: [:])
        #expect(changed.count > initial.count)
        #expect(traversals == 4)
        _ = cache.prepare(conversationID: "b", revision: 2, messages: [], results: [], changes: [:])
        #expect(cache.resultsByID.isEmpty)
        #expect(cache.prepare(conversationID: "b", revision: 2, messages: [], results: [], changes: [:]).isEmpty)
    }

    @Test func streamingTailMatchesFullPreparationWithoutTraversingHistory() {
        let cache = AskActivityOutputCache()
        let all = Self.messages(turns: 20, steps: 50)
        let messages = Array(all.filter { $0.role != "tool" }.dropLast())
        let results = all.filter { $0.role == "tool" }
        let lastID = messages.last!.id
        let changes = [lastID: [AskWorkspaceFileChange(path: "site/index.html", kind: .added)]]
        _ = cache.prepare(conversationID: "chat", revision: 1, messages: messages, results: results, changes: changes)
        let decodes = cache.decodeCount, preparations = cache.preparationCount
        for index in 0..<30 {
            let call = AskToolCall(id: "live-tool", function: .init(name: "files", arguments: #"{"action":"read"}"#))
            let live = AskMessage(id: "live", role: "assistant", text: index % 3 == 0 ? "" : "Stream \(index)",
                toolCalls: index % 3 == 2 ? nil : [call], createdAt: .distantPast, reasoning: "Thinking", runId: "live-run")
            let actual = cache.appendingProgress(live)
            let expected = AskActivity.items(messages + [live], results: results, fileChanges: changes)
            #expect(actual == expected)
            #expect(cache.appendingProgress(live) == expected)
        }
        #expect(cache.decodeCount == decodes)
        #expect(cache.preparationCount == preparations)
        #expect(cache.appendingProgress(messages.last) == cache.appendingProgress(nil))
        // Out-of-order receipts and file changes must use the complete evidence path.
        let live = AskMessage(id: "live", role: "assistant", text: "", toolCalls: [
            .init(id: "live-tool", function: .init(name: "web_fetch", arguments: #"{"url":"https://example.com"}"#))
        ], createdAt: .distantPast, runId: "live-run")
        let receipts = results + [AskMessage(id: "receipt", role: "tool", text: "Fetched", toolCallId: "live-tool", createdAt: .distantPast)]
        _ = cache.prepare(conversationID: "chat", revision: 2, messages: messages, results: receipts, changes: changes)
        #expect(cache.appendingProgress(live) == AskActivity.items(messages + [live], results: receipts, fileChanges: changes))
        _ = cache.prepare(conversationID: "chat", revision: 3, messages: messages + [live], results: receipts, changes: changes)
        #expect(cache.appendingProgress(live) == cache.appendingProgress(nil))
    }

    @Test func recoveryPresentationIsConstantTimeBetweenJournalOrConversationUpdates() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let value = AskRecoveryFixture.conversation()
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        let entries = (0..<10000).map { AskExecutionEntry(id: "receipt-\($0)") }
        fixture.model.recoveryEntries[value.id] = entries
        let before = fixture.model.recoveryPresentationBuilds
        let reference = AskRecoveryPresentation(run: value.run, entries: entries, deviceId: "device", local: false)
        for _ in 0..<1000 { #expect(fixture.model.recoveryPresentation == reference) }
        #expect(fixture.model.recoveryPresentationBuilds == before + 1)
        fixture.model.recoveryEntries[value.id] = []
        #expect(fixture.model.recoveryPresentation == AskRecoveryPresentation(run: value.run, entries: [], deviceId: "device", local: false))
        #expect(fixture.model.recoveryPresentationBuilds == before + 2)
        let revision = fixture.model.transcriptRevision
        fixture.model.fileChanges["run"] = []
        #expect(fixture.model.transcriptRevision > revision)
        fixture.model.newConversation()
        #expect(fixture.model.recoveryPresentation == AskRecoveryPresentation(run: nil, entries: [], deviceId: "device", local: false))
    }

    @Test func durableMessageFactsSurviveStreamingAndRefreshWithSnapshots() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        var value = AskConversation(id: "facts", title: "Facts", revision: 1, updatedAt: .distantPast,
                                    messages: Self.messages(turns: 100, steps: 20))
        value.run = .init(id: "facts-run", deviceId: "device", status: "running", steps: 1,
                          updatedAt: .distantPast, tools: [], pending: [], assistantId: "new-answer")
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        fixture.model.externallyDrivenConversations.insert(value.id)
        for _ in 0..<100 {
            #expect(fixture.model.imageRecoveryTarget == nil)
            #expect(fixture.model.showsResponseWaiting)
        }
        #expect(fixture.model.cachedConversationImages == false)
        #expect(fixture.model.cachedRunHasResponseText == false)
        fixture.model.applyFeatureQuickProgress(.init(owner: fixture.model.owner, id: value.id, runID: "facts-run",
            complete: false, progress: .init(text: "An answer is arriving")))
        #expect(!fixture.model.showsResponseWaiting)
        #expect(fixture.model.cachedRunHasResponseText == false)
        value.revision += 1
        value.messages.append(.init(id: "new-answer", role: "assistant", text: "Saved answer", createdAt: .distantPast))
        value.messages[0].image = "data:image/jpeg;base64,YQ=="
        try await fixture.model.accept(value, route: #require(fixture.model.credentials(for: value.id)))
        #expect(fixture.model.hasConversationImages)
        #expect(fixture.model.runHasResponseText)
        value.revision += 1
        value.run?.assistantId = "next-answer"
        try await fixture.model.accept(value, route: #require(fixture.model.credentials(for: value.id)))
        #expect(!fixture.model.runHasResponseText)
        fixture.model.newConversation()
        #expect(!fixture.model.hasConversationImages)
        #expect(!fixture.model.runHasResponseText)
    }

    @Test func scrollAdjustmentsCoalesceAndCancelStaleConversation() async throws {
        let scheduler = AskTranscriptScrollScheduler()
        var values: [Int] = []
        for value in 0..<100 { scheduler.schedule { values.append(value) } }
        try await Task.sleep(for: .milliseconds(20))
        #expect(values == [99])
        scheduler.schedule { values.append(-1) }
        scheduler.cancel()
        scheduler.schedule { values.append(100) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(values == [99, 100])
    }

    @Test func streamUpdatesDoNotInvalidateUnrelatedConversationViews() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        var value = AskRecoveryFixture.conversation()
        value.run?.inference = nil
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        fixture.model.externallyDrivenConversations.insert(value.id)
        var broad = 0, stream = 0, activity = 0
        let subscriptions = [fixture.model.objectWillChange.sink { broad += 1 },
            fixture.model.transcriptStream.objectWillChange.sink { stream += 1 },
            fixture.model.agentActivityChanges.sink { activity += 1 }]
        let revision = fixture.model.transcriptRevision
        fixture.model.applyFeatureQuickProgress(.init(owner: fixture.model.owner, id: value.id, runID: value.run!.id,
            complete: false, progress: .init(text: "Visible streamed answer")))
        #expect(broad == 0)
        #expect(stream == 1)
        #expect(activity == 1)
        #expect(fixture.model.liveProgress(fixture.model.selected!)?.text == "Visible streamed answer")
        #expect(fixture.model.transcriptRevision == revision)
        withExtendedLifetime(subscriptions) {}
    }

    private static func messages(turns: Int, steps: Int) -> [AskMessage] {
        var messages: [AskMessage] = []
        for turn in 0..<turns {
            let run = "run-\(turn)"
            messages.append(.init(id: "q-\(turn)", role: "user", text: "Build and verify the website \(turn)", createdAt: .distantPast, runId: run))
            for step in 0..<steps {
                let id = "\(turn)-\(step)"
                let call = AskToolCall(id: id, function: .init(name: "files", arguments: #"{"action":"read","path":"index.html"}"#))
                messages.append(.init(id: "call-" + id, role: "assistant", text: "", toolCalls: [call], createdAt: .distantPast, runId: run))
                messages.append(.init(id: "result-" + id, role: "tool", text: "File contents \(id) " + String(repeating: "verified content ", count: 30), toolCallId: id, createdAt: .distantPast, runId: run))
            }
            messages.append(.init(id: "answer-\(turn)", role: "assistant",
                text: "**Website \(turn) verified**\n\nThe responsive layout is ready.\n\n- Navigation works\n- Product filters work\n- Mobile layout verified\n\n```js\nconst ready = true;\n```",
                createdAt: .distantPast, runId: run))
        }
        return messages
    }
}
