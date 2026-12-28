import Foundation
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct AskRecoveryRenderTests {
    @Test func `uncertain execution can be inspected and stopped`() async throws {
        let fixture = try AskTestFixture()
        var value = AskRecoveryFixture.conversation()
        value.messages[0].text = "Update my weekly plan."
        value.messages[0].runId = value.run?.id
        var audit = AskRecoveryFixture.audit(value)
        audit.toolName = "browser"
        _ = try await fixture.cache.claimExecution(audit, owner: "owner")
        try await fixture.cache.saveReceipt(
            AskRecoveryFixture.timedOutReceipt(value),
            identity: audit.identity,
            owner: "owner"
        )
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        defer { fixture.model.resetSession() }

        #expect(fixture.model.recoveryPresentation.unknown)
        #expect(fixture.model.hasRecoveryDetails)
        fixture.model.inspectRecoveryDetails()
        #expect(fixture.model.inspectingRecovery)

        await fixture.model.endRecoveryRun()
        #expect(fixture.model.selected?.run?.status == "cancelled")
        fixture.model.dismissRecoveryInspector()
        #expect(!fixture.model.inspectingRecovery)
    }

    @Test func `reopened answer with an unfinished checklist has no interruption banner`() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        var value = AskRecoveryFixture.conversation()
        value.title = "1024 game"
        value.messages = [
            .init(id: "question", role: "user", text: "Build a 1024 game.", createdAt: Date()),
            .init(id: "answer", role: "assistant", text: "The game files are ready. Browser verification is still pending.", createdAt: Date())
        ]
        value.run?.status = "completed"
        value.run?.pending = []
        value.run?.plan = [.init(step: "Build game", status: "completed"),
                           .init(step: "Verify in browser", status: "in_progress")]
        value.run?.taskResolution = nil
        // Exercise the persisted representation, then reload the same conversation twice.
        value = try AskCoding.decoder().decode(AskConversation.self, from: AskCoding.encoder().encode(value))
        await fixture.api.seed(value)
        await fixture.model.refreshHistory()
        for _ in 1...2 {
            await fixture.model.select(value.id, reload: true)
            #expect(fixture.model.selected?.messages.last?.text == value.messages.last?.text)
            #expect(fixture.model.selected?.run?.plan == value.run?.plan)
            #expect(!fixture.model.hasRecoveryNotice)
        }
        #expect(fixture.tools.executions == 0)
        #expect(await fixture.api.results.isEmpty)
        #expect(await fixture.api.inferenceResults.isEmpty)
    }

    @Test func `completed conversation contains the answer without a recovery notice`() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        var value = AskRecoveryFixture.conversation()
        value.title = "Plan for the week"
        value.messages = [
            .init(id: "question", role: "user", text: "Help me plan this week.", createdAt: Date()),
            .init(
                id: "answer",
                role: "assistant",
                text: "Start with the release checklist, then prepare the demo.",
                createdAt: Date()
            )
        ]
        value.run?.status = "completed"
        value.run?.pending = []
        let audit = AskRecoveryFixture.audit(value)
        _ = try await fixture.cache.claimExecution(audit, owner: "owner")
        try await fixture.cache.saveReceipt(AskRecoveryFixture.receipt(value), identity: audit.identity, owner: "owner")
        try await fixture.cache.recordExecution(id: "run/call", event: .acknowledged, owner: "owner")
        await fixture.api.seed(value)
        await fixture.model.refreshHistory()
        await fixture.model.select(value.id)
        #expect(!fixture.model.hasRecoveryNotice)

        #expect(fixture.model.selected?.messages.last?.text == value.messages.last?.text)
    }

    @Test func `uncertain stopped task has one clear decision without retry or continue`() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        var value = AskRecoveryFixture.conversation()
        value.title = "Update the weekly plan"
        value.messages[0].text = "Update my weekly plan."
        value.messages[0].runId = value.run?.id
        value.run?.status = "cancelled"
        _ = try await fixture.cache.claimExecution(AskRecoveryFixture.audit(value), owner: "owner")
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        let state = fixture.model.recoveryPresentation
        #expect(state.unknown)
        #expect(!state.canInspect && !state.canContinue && !state.canEnd)
    }

    @Test func `recovery guidance is localized in every supported language`() throws {
        let keys = ["unknown", "unknownBody", "checkBody", "endBody", "binding", "otherDevice", "saved", "savedBody",
                    "paused", "activeBody", "finished", "finishedBody", "inspect", "retransmit", "continue", "close",
                    "end", "followUpBody", "message", "stopped", "checkAndContinue", "details", "recommended",
                    "option.check", "option.checkBody", "option.refresh", "option.refreshBody",
                    "option.continue", "option.self", "option.stop", "timeline.unknown", "timeline.paused",
                    "timeline.done", "unknownToolBody", "tool.browser", "tool.computer",
                    "tool.command", "tool.model", "tool.other"].map { "ask.recovery." + $0 }
        for language in AppLanguage.allCases {
            let path = try #require(language.bundleLocalizationCandidates.compactMap {
                Bundle.module.path(forResource: $0, ofType: "lproj")
            }.first)
            let bundle = try #require(Bundle(path: path))
            for key in keys {
                let text = bundle.localizedString(forKey: key, value: nil, table: nil)
                #expect(text != key && !text.isEmpty, "Missing \(key) in \(language.rawValue)")
                for term in ["receipt", "回执", "回執", "toolVersion", "argumentsHash", "operationId"] {
                    #expect(!text.contains(term), "Internal term in \(key) for \(language.rawValue)")
                }
            }
        }
    }
}

extension AskRecoveryRenderTests {
    @Test func `ordinary pause has no details entry even when progress is available`() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        var value = AskRecoveryFixture.conversation()
        value.run?.steps = 67
        value.run?.pending = [.init(
            id: "next",
            function: .init(name: "run_command", arguments: #"{"command":"private command"}"#)
        )]
        value.run?.plan = [.init(step: "检查现有页面结构与脚本引用", status: "completed"),
                           .init(step: "确认脚本文件已写入并通过语法检查", status: "completed"),
                           .init(step: "修复脚本与页面选择器不一致的地方", status: "in_progress"),
                           .init(step: "预览并验证导航、筛选和表单交互", status: "pending")]
        let audit = AskRecoveryFixture.audit(value)
        #expect(try await fixture.cache.claimExecution(audit, owner: "owner"))
        try await fixture.cache.saveReceipt(AskRecoveryFixture.receipt(value), identity: audit.identity, owner: "owner")
        try await fixture.cache.recordExecution(id: audit.identity.key, event: .acknowledged, owner: "owner")
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        #expect(fixture.model.recoveryDetails.reason == .unrecorded)
        #expect(!fixture.model.hasRecoveryDetails)
        fixture.model.inspectRecoveryDetails()
        #expect(!fixture.model.inspectingRecovery)
        #expect(fixture.tools.executions == 0)
        #expect(await fixture.api.results.isEmpty)
        #expect(await fixture.api.inferenceResults.isEmpty)
    }
}
