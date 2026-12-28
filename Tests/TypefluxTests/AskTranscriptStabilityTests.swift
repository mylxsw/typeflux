import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Transcript status stability", .serialized, .exclusiveUIState)
@MainActor
struct AskTranscriptStabilityTests {
    @Test func visibleIdentitySurvivesToolPreambleAndDoesNotCollideWithActivity() {
        let message = AskMessage(id: "answer", role: "assistant", text: "Checking", createdAt: .distantPast)
        let text = AskTranscriptItem(kind: .message(message))
        let note = AskTranscriptItem(kind: .message(message), isProgress: true)
        let activity = AskTranscriptItem(kind: .activity(.init(id: message.id, messages: [message])))
        #expect(text.viewID == note.viewID)
        #expect(text.viewID != activity.viewID)
    }

    @Test func liveStateRetainsOnlyTheCurrentUncommittedStep() {
        let state = AskTranscriptLiveMessageState()
        var run = AskRun(id: "run", deviceId: "device", status: "running", steps: 1,
                         updatedAt: .distantPast, tools: [], pending: [], assistantId: "live")
        var message = AskMessage(id: "live", role: "assistant", text: "Checking", createdAt: .distantPast, runId: "run")
        func resolve(_ message: AskMessage?, conversation: String? = "chat", committed: Bool = false) -> AskMessage? {
            state.resolve(conversationID: conversation, run: run, message: message, isCommitted: { _ in committed })
        }
        #expect(resolve(message) == message)
        #expect(resolve(nil) == message)
        var empty = message; empty.text = " \n"
        #expect(resolve(empty) == message)
        var stale = message; stale.id = "previous"
        #expect(resolve(stale) == message)
        #expect(resolve(nil, committed: true) == nil)
        #expect(resolve(nil) == nil)
        #expect(resolve(message) == message)
        #expect(resolve(nil, conversation: "other") == nil)
        #expect(resolve(message) == message)
        run.assistantId = "next"
        #expect(resolve(nil) == nil)
        run.assistantId = "live"
        #expect(resolve(message) == message)
        run.id = "new-run"
        #expect(resolve(nil) == nil)
        message.runId = "new-run"
        #expect(resolve(message) == message)
        run.status = "completed"
        #expect(resolve(nil) == nil)
        #expect(resolve(message) == message)
        #expect(resolve(message, committed: true) == nil)
        run.status = "running"
        #expect(resolve(nil) == nil)
        #expect(resolve(message) == message)
        #expect(resolve(nil, conversation: nil) == nil)
    }

    @Test func continuePendingTaskUsesRetryInsteadOfOnlyReloadingHistory() async throws {
        let f = try AskTestFixture()
        defer { f.model.resetSession() }
        var c = AskConversation(id: "pending-task", title: "Website", revision: 1, updatedAt: .distantPast,
            messages: [.init(id: "user", role: "user", text: "Build website", createdAt: .distantPast)])
        c.run = .init(id: "run", deviceId: "device", status: "completed", steps: 174,
            updatedAt: .distantPast, tools: [], pending: [])
        c.run?.plan = [.init(step: "Verify interactions", status: "pending")]
        await f.api.seed(c)
        await f.model.select(c.id)
        #expect(f.model.selected?.run?.canContinueTask == true)
        f.model.resume()
        try await f.wait { f.model.busyIds.isEmpty && (f.model.selected?.revision ?? 0) > c.revision }
        #expect(await f.api.retryModels.count == 1)
        #expect(f.tools.executions == 0)
        #expect(f.model.error == nil)
    }

    @Test func terminalSnapshotDoesNotResurrectReasoningOnlyPlaceholder() {
        let state = AskTranscriptLiveMessageState()
        var run = AskRun(id: "run", deviceId: "device", status: "running", steps: 1,
                         updatedAt: .distantPast, tools: [], pending: [], assistantId: "live")
        let thought = AskMessage(id: "live", role: "assistant", text: "", createdAt: .distantPast,
                                 reasoning: "Checking", reasoningMilliseconds: 1000, runId: "run")
        #expect(state.resolve(conversationID: "chat", run: run, message: thought, isCommitted: { _ in false }) != nil)
        run.status = "completed"
        #expect(state.resolve(conversationID: "chat", run: run, message: thought, isCommitted: { _ in false }) == nil)
        run.assistantId = nil
        #expect(state.resolve(conversationID: "chat", run: run, message: nil, isCommitted: { _ in false }) == nil)
    }

    @Test func stopReasonIsNotRepeatedBesideAnIdenticalAnswer() {
        let call = AskToolCall(id: "call", function: .init(name: "files", arguments: "{}"))
        let message = AskMessage(id: "tool", role: "assistant", text: "", toolCalls: [call], createdAt: .distantPast, runId: "run")
        let group = AskActivityGroup(id: "group", messages: [message])
        var run = AskRun(id: "run", deviceId: "device", status: "completed", steps: 1,
                         updatedAt: .distantPast, tools: [], pending: [])
        run.taskResolution = .init(outcome: "blocked", reason: "Specific missing dependency")
        let answer = AskMessage(id: "answer", role: "assistant", text: "Specific missing dependency", createdAt: .distantPast, runId: "run")
        #expect(AskActivity.resolution(for: group, run: run, isLatest: true, answers: [answer]) == nil)
        #expect(AskActivity.resolution(for: group, run: run, isLatest: true, answers: []) == run.taskResolution)
    }

    @Test func emptyStepsPreserveGroupingAndOutcomeAttribution() {
        let call = AskToolCall(id: "call", function: .init(name: "files", arguments: "{}"))
        let first = AskMessage(id: "first", role: "assistant", text: "", toolCalls: [call], createdAt: .distantPast, runId: "run")
        let empty = AskMessage(id: "empty", role: "assistant", text: "", createdAt: .distantPast, runId: "run")
        var next = first; next.id = "next"
        let rows = AskActivity.items([first, empty, next], results: [])
        #expect(rows.count == 1)
        if case let .activity(group) = rows.first?.kind { #expect(group.messageIds == ["first", "next"]) }
        else { Issue.record("Empty transport steps must not split the activity") }
        var image = empty; image.image = "data:image/png;base64,AA=="
        #expect(image.hasTranscriptContent)
        var reasoning = empty; reasoning.reasoning = "Thinking"
        #expect(reasoning.hasTranscriptContent)
        let cache = AskActivityOutputCache()
        _ = cache.prepare(conversationID: "chat", messages: [first], results: [], changes: [:])
        #expect(cache.containsCommittedMessage(first.id))
        #expect(!cache.containsCommittedMessage(empty.id))
        #expect(cache.appendingProgress(empty) == AskActivity.items([first, empty], results: []))
        #expect(cache.appendingProgress(next) == rows)
        let changes = [first.id: [AskWorkspaceFileChange(path: "outputs/site.html", kind: .added)]]
        _ = cache.prepare(conversationID: "chat", messages: [first], results: [], changes: changes)
        let incremental = cache.appendingProgress(empty)
        #expect(incremental == AskActivity.items([first, empty], results: [], fileChanges: changes))
        if case let .outcome(outcome) = incremental.last?.kind {
            #expect(outcome.messageIDs == [first.id, empty.id])
            #expect(outcome.changes.count == 1)
        } else { Issue.record("File results must survive an empty step") }
    }

    @Test func previousRunsDoNotHideNewWaitingAndModelCacheRefreshes() async throws {
        let f = try AskTestFixture()
        defer { f.model.resetSession() }
        let call = AskToolCall(id: "call", function: .init(name: "files", arguments: "{}"))
        var value = AskConversation(id: "waiting-cache", title: "Waiting", revision: 1, updatedAt: .distantPast,
            messages: [.init(id: "old", role: "assistant", text: "", toolCalls: [call], createdAt: .distantPast, runId: "old-run")])
        value.run = .init(id: "run", deviceId: "device", status: "running", steps: 1,
                         updatedAt: .distantPast, tools: [], pending: [], assistantId: "live")
        await f.api.seed(value); await f.model.select(value.id)
        #expect(!f.model.runHasToolActivity)
        #expect(f.model.showsResponseWaiting)
        #expect(f.model.cachedRunHasToolActivity == false)
        value.messages.append(.init(id: "step", role: "assistant", text: "", toolCalls: [call], createdAt: .distantPast, runId: "run"))
        value.revision += 1
        try await f.model.accept(value, route: #require(f.model.credentials(for: value.id)))
        #expect(f.model.runHasToolActivity)
        #expect(!f.model.showsResponseWaiting)
        #expect(AskResponseWaiting.isVisible(phase: .working(step: 1), pendingSubmission: true, run: value.run,
            messages: value.messages, progress: nil, hasError: false))
    }

    @Test func emptyProgressDoesNotSplitAnExistingActivity() {
        let call = AskToolCall(id: "first-call", function: .init(name: "files", arguments: "{}"))
        let step = AskMessage(id: "first", role: "assistant", text: "", toolCalls: [call], createdAt: .distantPast, runId: "run")
        let empty = AskMessage(id: "next", role: "assistant", text: "", createdAt: .distantPast, runId: "run")
        let cache = AskActivityOutputCache()
        let initial = cache.prepare(conversationID: "chat", messages: [step], results: [], changes: [:])
        #expect(cache.appendingProgress(empty) == initial)
        #expect(AskActivity.items([step, empty], results: []) == initial)
    }

    @Test func toolProgressDoesNotShowASecondWaitingIndicator() {
        let run = AskRun(id: "run", deviceId: "device", status: "running", steps: 1,
                         updatedAt: .distantPast, tools: [], pending: [], assistantId: "live")
        let call = AskToolCall(id: "call", function: .init(name: "files", arguments: "{}"))
        #expect(!AskResponseWaiting.isVisible(phase: .working(step: 1), pendingSubmission: false, run: run,
            messages: [], progress: .init(toolCalls: [call]), hasError: false))
        let committed = AskMessage(id: "previous", role: "assistant", text: "", toolCalls: [call], createdAt: .distantPast, runId: "run")
        #expect(!AskResponseWaiting.isVisible(phase: .working(step: 2), pendingSubmission: false, run: run,
            messages: [committed], progress: nil, hasError: false))
    }

}
