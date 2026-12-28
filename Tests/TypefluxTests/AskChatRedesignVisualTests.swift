import Foundation
import Testing
@testable import Typeflux

/// Recovery decisions taken from the card and the inspector.
@Suite("Chat recovery decisions", .serialized, .exclusiveUIState)
@MainActor
struct AskRecoveryDecisionTests {
    private func uncertain(_ fixture: AskTestFixture) async throws -> AskConversation {
        var value = AskRecoveryFixture.conversation()
        value.messages[0].runId = value.run?.id
        value.run?.steps = 7
        _ = try await fixture.cache.claimExecution(AskRecoveryFixture.audit(value), owner: "owner")
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        return value
    }

    @Test func checkAndContinuePreservesTheRunAndDraftWithoutSendingAMessage() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let value = try await uncertain(fixture)
        #expect(fixture.model.recoveryPresentation.unknown)
        #expect(fixture.model.runPhase == .needsDecision(step: 7))
        fixture.model.draft.text = "keep what I typed"
        fixture.model.inspectingRecovery = true
        await fixture.model.checkAndContinueRecovery()
        try await fixture.wait {
            !fixture.model.busyIds.contains(value.id) && fixture.model.selected?.run?.status == "completed"
        }
        let sends = await fixture.api.sends
        #expect(sends.isEmpty)
        #expect(await fixture.api.cancellations.isEmpty)
        #expect(await fixture.api.recoveries.count == 1)
        #expect(fixture.model.selected?.run?.id == value.run?.id)
        #expect(fixture.model.draft.text == "keep what I typed")
        #expect(!fixture.model.inspectingRecovery)
        #expect(!fixture.model.recoveryPresentation.isVisible)
        #expect(fixture.model.runPhase == .completed(steps: 7))
    }

    @Test func checkAndContinueIsRefusedOnAnotherDevice() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        var value = AskRecoveryFixture.conversation()
        value.run?.deviceId = "elsewhere"
        _ = try await fixture.cache.claimExecution(AskRecoveryFixture.audit(value), owner: "owner")
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        #expect(fixture.model.recoveryPresentation.otherDevice)
        await fixture.model.checkAndContinueRecovery()
        #expect(await fixture.api.sends.isEmpty)
        #expect(fixture.model.selected?.run?.status == "waiting_tool")
    }

    @Test func performRoutesEveryChoice() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let value = try await uncertain(fixture)
        fixture.model.inspectingRecovery = true
        fixture.model.performRecovery(.selfCheck)
        #expect(!fixture.model.inspectingRecovery)
        #expect(fixture.model.selected?.run?.status == "waiting_tool")

        fixture.model.performRecovery(.stop)
        try await fixture.wait { fixture.model.selected?.run?.status == "cancelled" }
        #expect(fixture.model.runPhase == .needsDecision(step: 7))
        #expect(await fixture.api.sends.isEmpty)

        // Neither of these may dispatch anything while the outcome is unknown.
        fixture.model.inspectingRecovery = true
        fixture.model.performRecovery(.continueRun)
        fixture.model.performRecovery(.refresh)
        // Let the refresh start before waiting for it to finish.
        try await Task.sleep(for: .milliseconds(30))
        try await fixture.wait { !fixture.model.recoveryWorking }
        #expect(await fixture.api.sends.isEmpty)
        #expect(fixture.model.selected?.id == value.id)

        fixture.model.performRecovery(.checkAndContinue)
        await Task.yield()
        #expect(fixture.model.selected?.run?.status == "cancelled")
        #expect(await fixture.api.sends.isEmpty)
        #expect(await fixture.api.recoveries.isEmpty)
    }

    @Test func followUpNeedsAConversation() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        fixture.model.sendFollowUp("Finish the draft")
        try await Task.sleep(for: .milliseconds(20))
        #expect(await fixture.api.sends.isEmpty)
    }
}

@Suite("Chat workflow recovery", .serialized, .exclusiveUIState)
@MainActor
struct AskChatRedesignVisualTests {
    private static let title = "帮我创建一个能够查询当前城市天气的 workflow"
    private func authoring(_ chat: AskTestFixture, _ fixture: AskWorkflowFixture) -> AskWorkflowAuthoringStore {
        let authoring = AskWorkflowAuthoringStore(workflows: fixture.store,
            root: fixture.home.appendingPathComponent("Authoring"),
            staging: .init(root: fixture.home.appendingPathComponent("previews")), owner: { "owner" })
        chat.model.workflowAuthoring = authoring
        authoring.onChange = { [weak model = chat.model] in model?.objectWillChange.send() }
        return authoring
    }

    private func weatherManifest(complete: Bool) -> String {
        var object: [String: Any] = [
            "schema": 1, "id": "local.weather", "name": "Weather", "description": "查询当前所在城市的实时天气",
            "keywords": complete ? [["keyword": "weather"], ["keyword": "tq"]] : [],
            "output": "items"
        ]
        object["command"] = complete
            ? ["runtime": "zsh", "inline": "print -r -- '{\"items\":[{\"title\":\"杭州 · 晴 22°C\",\"subtitle\":\"体感 21° · 湿度 40% · 东北风 2 级\"},{\"title\":\"明天 · 多云 16°–24°C\",\"subtitle\":\"降水概率 10%\"}]}'"]
            : ["runtime": "python3", "script": "main.py"]
        return AskWorkflowDraft.format(object)!
    }

    private func conversation(unknown: Bool) -> AskConversation {
        let start = AskToolCall(id: "start", function: .init(name: "workflow_start", arguments: #"{"name":"Weather"}"#))
        let write = AskToolCall(id: "call", function: .init(name: "workflow_propose", arguments: "{}"))
        var value = AskConversation(id: "weather", title: Self.title, revision: 3, updatedAt: Date(), messages: [
            .init(id: "question", role: "user", text: Self.title + "。", createdAt: Date(), runId: "run"),
            .init(id: "step", role: "assistant", text: "", toolCalls: unknown ? [start, write] : [start],
                  createdAt: Date(), runId: "run"),
            .init(id: "start-result", role: "tool", text: "{}", toolCallId: "start", createdAt: Date(), runId: "run")
        ])
        if !unknown {
            value.messages.append(.init(id: "answer", role: "assistant",
                text: "已生成 Weather 工作流：在超级搜索框里输入 weather 或 tq 即可查询当前城市的实时天气。可以先在右侧试运行，确认结果后再保存到超级搜索。",
                createdAt: Date(), runId: "run"))
        }
        value.run = .init(id: "run", deviceId: "device", status: unknown ? "waiting_tool" : "completed",
                          steps: unknown ? 7 : 9, updatedAt: Date(), tools: [], pending: unknown ? [write] : [])
        value.usage = .init(version: 1, since: Date(), historicalGap: false,
                            total: .init(microcredits: 1_328_970_000, calls: 9), runs: [:])
        return value
    }

    private func audit(_ value: AskConversation) -> AskExecutionAudit {
        .init(identity: .init(owner: "owner", conversation: value, run: value.run!, callId: "call", kind: "tool"),
              toolVersion: "v1", argumentsHash: AskToolPolicy.digest("input"))
    }

    @Test func uncertainRunWithIncompleteDraft() async throws {
        let chat = try AskTestFixture(), fixture = try AskWorkflowFixture()
        defer { chat.model.resetSession(); try? FileManager.default.removeItem(at: chat.root) }
        let authoring = authoring(chat, fixture)
        let value = conversation(unknown: true)
        _ = try await chat.cache.claimExecution(audit(value), owner: "owner")
        await chat.api.seed(value)
        await chat.model.refreshHistory()
        await chat.model.select(value.id)
        let session = try authoring.start(value.id, name: "Weather", workflowID: nil)
        _ = session.submit(.init(summary: "Draft", manifestText: weatherManifest(complete: false), files: [:], deletes: []))
        #expect(session.checklist.missing == 2)
        #expect(chat.model.runPhase == .needsDecision(step: 7))

        #expect(!chat.model.recoveryDetails.hasUsefulDetails)
        var timedOut = AskRecoveryFixture.conversation()
        timedOut.run?.id = "timed-out"
        let timedOutAudit = AskRecoveryFixture.audit(timedOut)
        try #require(try await chat.cache.claimExecution(timedOutAudit, owner: "owner"))
        try await chat.cache.saveReceipt(AskRecoveryFixture.timedOutReceipt(timedOut),
                                         identity: timedOutAudit.identity, owner: "owner")
        await chat.api.seed(timedOut)
        await chat.model.select(timedOut.id)
        try #require(chat.model.recoveryDetails.hasUsefulDetails)
        #expect(chat.model.recoveryDetails.reason == .timedOut)

    }

    @Test func completedRunWithReadyDraft() async throws {
        let chat = try AskTestFixture(), fixture = try AskWorkflowFixture()
        defer { chat.model.resetSession(); try? FileManager.default.removeItem(at: chat.root) }
        let authoring = authoring(chat, fixture)
        let value = conversation(unknown: false)
        await chat.api.seed(value)
        await chat.model.refreshHistory()
        await chat.model.select(value.id)
        let session = try authoring.start(value.id, name: "Weather", workflowID: nil)
        _ = session.submit(.init(summary: "Ready", manifestText: weatherManifest(complete: true), files: [:], deletes: []))
        #expect(session.checklist.isComplete)
        session.query = "杭州"
        session.tester.searchPath = { "/bin:/usr/bin" }
        _ = await session.testLatestProposal([.init(query: session.query)])
        #expect(session.currentPreview?.result.succeeded == true)
        #expect(chat.model.runPhase == .completed(steps: 9))

        var failing = try #require(session.draft.manifest)
        failing.command.inline = "print -u2 'no network'; exit 3"
        session.edit(text: String(decoding: try AskWorkflowStore.encode(failing), as: UTF8.self), path: "workflow.json")
        #expect(session.problems.isEmpty, "\(session.problems)")
        let results = await session.testLatestProposal([.init(query: "杭州")])
        #expect(results?.first?.succeeded == false, "\(String(describing: session.message))")
        #expect(session.currentPreview?.result.succeeded == false)
        failing.command.inline = "sleep 3"
        session.edit(text: String(decoding: try AskWorkflowStore.encode(failing), as: UTF8.self), path: "workflow.json")
        let running = Task { await session.testLatestProposal([.init(query: "杭州")]) }
        try await chat.wait { session.isRunning }
        session.cancel()
        _ = await running.value

        let saved = try session.save()
        #expect(fixture.store.workflow("local.weather")?.hash == saved.hash)
    }
}
