import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask composer notices", .exclusiveUIState)
@MainActor
struct AskComposerNoticeTests {
    @Test func noticesAreOrderedMostUrgentFirst() {
        let notices = AskComposerNotice.resolve(sendError: "send", voiceError: "voice",
                                                attachment: "file", screenshot: "shot")
        #expect(notices.map(\.kind) == [.sendError, .voice, .attachment, .screenshot])
        #expect(notices.map(\.text) == ["send", "voice", "file", "shot"])
    }

    @Test func emptyAndMissingNoticesAreSkipped() {
        #expect(AskComposerNotice.resolve(sendError: nil, voiceError: nil, attachment: nil, screenshot: nil).isEmpty)
        let notices = AskComposerNotice.resolve(sendError: "  ", voiceError: nil, attachment: "\n", screenshot: "shot")
        #expect(notices.map(\.kind) == [.screenshot])
    }

    @Test func noSpeechVoiceNoticeIsHiddenInEveryLanguage() {
        let previousLanguage = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(previousLanguage) }
        for language in AppLanguage.allCases {
            AppLocalization.shared.setLanguage(language)
            let notices = AskComposerNotice.resolve(
                sendError: nil, voiceError: L("workflow.transcription.noSpeech"),
                attachment: "file", screenshot: nil
            )
            #expect(notices.map(\.kind) == [.attachment])
        }
    }

    @Test func otherVoiceErrorsAndNonVoiceNoticesRemainVisible() {
        for message in [L("workflow.recording.tooShort"), "Microphone permission denied", "Network unavailable"] {
            let notices = AskComposerNotice.resolve(
                sendError: nil, voiceError: message, attachment: nil, screenshot: nil
            )
            #expect(notices == [AskComposerNotice(kind: .voice, text: message)])
        }
        let message = L("workflow.transcription.noSpeech")
        let notices = AskComposerNotice.resolve(
            sendError: message, voiceError: message, attachment: message, screenshot: message
        )
        #expect(notices.map(\.kind) == [.sendError, .attachment, .screenshot])
    }

    @Test func noticeToneAndSymbolFollowTheirKind() {
        let notices = AskComposerNotice.resolve(sendError: "a", voiceError: "b", attachment: "c", screenshot: "d")
        #expect(notices.map(\.tone) == [.warning, .warning, .warning, .info])
        #expect(notices.map(\.systemImage) == [nil, "mic.slash", "paperclip", nil])
        #expect(notices.first?.id == .sendError)
    }

    @Test func onlyOneRowShowsUntilExpanded() {
        #expect(AskComposerNotice.visibleCount(total: 0, expanded: false) == 0)
        #expect(AskComposerNotice.visibleCount(total: 0, expanded: true) == 0)
        #expect(AskComposerNotice.visibleCount(total: 1, expanded: false) == 1)
        #expect(AskComposerNotice.visibleCount(total: 3, expanded: false) == 1)
        #expect(AskComposerNotice.visibleCount(total: 3, expanded: true) == 3)
    }

    @Test func nothingSitsUnderTheComposer() {
        // The keyboard hint row is gone; the card keeps a plain bottom inset.
        #expect(AskMetrics.composerBottomInset == 22)
        #expect(L("ask.notice.more", 2).contains("2"))
        #expect(L("ask.notice.less") != "ask.notice.less")
    }

    @Test func confirmationsDefaultToAShortNote() async throws {
        let fixture = try AskTestFixture()
        fixture.model.confirm("Switched")
        #expect(fixture.model.commandFeedback == "Switched")
        // A newer confirmation replaces the older one, and the older timer leaves it alone.
        fixture.model.confirm("Copied", for: .milliseconds(400))
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.model.commandFeedback == "Copied")
        for _ in 0 ..< 100 where fixture.model.commandFeedback != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fixture.model.commandFeedback == nil)
    }

    @Test func noticeViewsRender() async throws {
        _ = NSApplication.shared
        var expanded = false
        var dismissed: [AskComposerNotice.Kind] = []
        let notices = AskComposerNotice.resolve(sendError: nil, voiceError: "Microphone is off",
                                                attachment: "video.mov is not supported", screenshot: nil)
        let view = VStack(spacing: 12) {
            AskComposerNoticeStack(notices: notices, expanded: Binding(get: { expanded }, set: { expanded = $0 }),
                                   dismiss: { kind in { dismissed.append(kind) } })
            AskComposerNoticeStack(notices: notices, expanded: .constant(true), dismiss: { _ in nil })
            AskComposerFootnote(text: "Switched to coding/auto")
            AskSystemLine(text: "Switched to a vision model", systemImage: "eye", actionTitle: "Undo",
                          action: {}, onDismiss: {})
            AskBanner(text: "Notice", more: "+1 more", onMore: {})
        }
        .frame(width: 680)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 680, height: 400)
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        #expect(hosting.fittingSize.height > 100)
        #expect(dismissed.isEmpty)
    }
}

@Suite("Ask launcher notices", .serialized, .exclusiveUIState)
@MainActor
struct AskLauncherNoticeLayoutTests {
}

/// Renders the composer's notices: a failed run and a model switch in the
/// transcript, a notice row and a confirmation in the card. The PNGs land in
/// TYPEFLUX_ASK_SNAPSHOTS when it is set, otherwise in a temporary directory.
@Suite("Ask notice snapshots", .serialized, .exclusiveUIState)
@MainActor
struct AskNoticeVisualTests {
    private func snapshot(_ hosting: NSView, to url: URL) throws {
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url)
        #expect(png.count > 10000)
    }

    /// A conversation whose last run failed, with a model switch, two notices and a confirmation.
    private func noticeFixture() async throws -> AskTestFixture {
        let fixture = try AskTestFixture()
        let now = Date()
        let messages: [AskMessage] = [
            .init(id: "q1", role: "user", text: "讲讲这一屏在做什么", createdAt: now),
            .init(id: "a1", role: "assistant", text: "这是 Typeflux 的「对话」窗口。左侧是对话列表，中间是对话内容。", createdAt: now),
            .init(id: "q2", role: "user", text: "再帮我把它翻成英文", createdAt: now)
        ]
        let run = AskRun(id: "run", deviceId: "device", status: "failed", error: "回答中断：网络连接已断开",
                         steps: 1, updatedAt: now, tools: [], pending: [])
        let conversation = AskConversation(id: "notices", title: "讲讲这一屏在做什么", revision: 1, updatedAt: now,
                                           messages: messages, run: run)
        await fixture.api.seed(conversation)
        await fixture.model.refreshHistory()
        await fixture.model.select(conversation.id)
        fixture.model.visionSwitch = AskVisionSwitch(draftKey: "notices", from: "local:llama3.2",
                                                     to: "local:qwen2.5-vl")
        fixture.model.screenshotNotice = L("ask.image.detached")
        fixture.model.attachmentNotice = .message("video.mov 无法添加")
        fixture.model.commandFeedback = L("ask.command.modelChanged", "coding/auto")
        return fixture
    }

}
