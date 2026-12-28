import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// Native conversation behavior with isolated, synthetic data.
@Suite("Ask native window and conversation behavior", .serialized, .exclusiveUIState)
@MainActor
struct AskConversationVisualTests {
    @Test func nativeWindowTransitionFollowsExplicitSubmission() async throws {
        _ = NSApplication.shared
        let fixture = try AskTestFixture()
        let suite = "ask-window-tests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            NSWindow.removeFrame(usingName: suite)
        }
        defer { fixture.model.resetSession() }
        let policy = AskWindowActivationPolicy()
        let dock = DockVisibilityController(app: policy)
        let controller = AskConversationWindowController(settings: SettingsStore(defaults: defaults), model: fixture.model,
                                                        dockVisibility: dock, conversationFrameAutosaveName: suite)
        func window(_ suffix: String) -> NSWindow? {
            if suffix == "launcher" { return controller.launcherWindow }
            return NSApp.windows.first { $0.delegate === controller && $0.identifier?.rawValue == "ai.gulu.app.typeflux.window.ask-" + suffix }
        }
        defer {
            controller.dismissLauncher()
            if let chat = window("conversations") { _ = controller.windowShouldClose(chat) }
        }
        controller.showLauncher()
        try await fixture.wait { window("launcher")?.isVisible == true }
        let launcher = try #require(window("launcher"))
        try await fixture.wait { launcher.firstResponder is NSTextView }
        #expect(launcher.firstResponder is NSTextView)
        #expect(window("conversations")?.isVisible != true)
        #expect(policy.currentActivationPolicy == .accessory)
        controller.showLauncher()
        fixture.model.launcherDraft.text = "A real input, with a stubbed service"
        fixture.model.submitLauncher()
        try await fixture.wait { fixture.model.busyIds.isEmpty }
        #expect(!launcher.isVisible)
        let chat = try #require(window("conversations"))
        #expect(chat.isVisible)
        #expect(policy.currentActivationPolicy == .regular)
        chat.miniaturize(nil)
        try await fixture.wait { chat.isMiniaturized }
        #expect(policy.currentActivationPolicy == .regular)
        controller.showConversation()
        try await fixture.wait { !chat.isMiniaturized }
        #expect(chat.isVisible)
        fixture.model.onControlChanged?(true)
        #expect(!chat.isVisible)
        fixture.model.onControlChanged?(false)
        #expect(chat.isVisible)
        #expect(!controller.windowShouldClose(chat))
        #expect(!chat.isVisible)
        #expect(policy.currentActivationPolicy == .accessory)
        controller.showConversation()
        #expect(chat.isVisible)
        controller.dismissLauncher()
        let otherWindow = NSObject()
        dock.setPresented(true, for: otherWindow)
        _ = controller.windowShouldClose(chat)
        #expect(policy.currentActivationPolicy == .regular)
        dock.setPresented(false, for: otherWindow)
        #expect(policy.currentActivationPolicy == .accessory)
    }

    @Test func openingConversationAlwaysShowsLatestMessages() async throws {
        let f = try AskTestFixture()
        for id in ["long-a", "long-b"] {
            await f.api.seed(.init(id: id, title: id, revision: 1, updatedAt: Date(), messages: (0..<50).map {
                .init(id: "\(id)-\($0)", role: $0.isMultiple(of: 2) ? "user" : "assistant", text: "Message \($0)", createdAt: Date())
            }))
        }
        await f.model.select("long-a")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: AskConversationView(model: f.model))
        window.contentView = hosting; window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(300))
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        let scroll = try #require(scrollViews(hosting).first { $0.frame.width > 300 && $0.frame.height > 200 })
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 400)); scroll.reflectScrolledClipView(scroll.contentView)
        await f.model.select("long-b")
        try await Task.sleep(for: .milliseconds(150))
        await f.model.select("long-a")
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.transcriptPositions["long-a"] == "bottom")
        f.model.resetSession()
    }

    @Test func imageRecoverySettlesAfterResuming() async throws {
        let fixture = try await AskImageCapabilityTests().fixture()
        defer { fixture.model.resetSession() }
        fixture.model.selectModel("cloud:text", launcher: true)
        fixture.model.launcherScreenshotNotice = nil
        fixture.model.launcherDraft.text = "帮我整理这段文字"
        var value = AskImageCapabilityTests().conversation()
        value.title = "讲讲这一屏在做什么"
        let call = AskToolCall(id: "capture", type: "function", function: .init(name: "computer", arguments: #"{"action":"screenshot"}"#))
        value.messages.insert(.init(id: "question", role: "user", text: value.title, createdAt: value.updatedAt), at: 0)
        value.messages.insert(.init(id: "assistant", role: "assistant", text: "我先看一下当前屏幕的内容。", toolCalls: [call], createdAt: value.updatedAt), at: 1)
        await fixture.api.seed(value)
        await fixture.model.select(value.id)
        let target = try #require(fixture.model.imageRecoveryTarget)
        fixture.model.selectModel("cloud:vision", launcher: false)
        await fixture.api.hold(value.id)
        fixture.model.resumeImage(target, reference: "cloud:vision")
        await fixture.api.release(value.id)
        try await fixture.wait { fixture.model.busyIds.isEmpty }

    }

    @Test func signedOutLocalConversationsLoadUsageRecords() async throws {
        let suite = "local-usage-visual-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = AskModelProfile(name: "Local model", baseURL: "http://127.0.0.1:11434/v1", model: "qwen3:14b")
        defaults.set(try JSONEncoder().encode([profile]), forKey: "llm.model.profiles")
        let library = AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false)
        let fixture = try AskTestFixture(localOnly: true, modelLibrary: library)
        defer { fixture.model.resetSession() }
        let engine = AskLocalEngine(directory: fixture.root.appendingPathComponent("local"))
        let queued = try await engine.send(conversationId: "local-usage", request: .init(
            id: "question", deviceId: "device", text: "帮我整理这周的发布计划。", tools: [], modelRef: profile.reference), token: "")
        let run = try #require(queued.run)
        let value = try await engine.inferenceResult(conversationId: queued.id, request: .init(
            runId: run.id, deviceId: run.deviceId, inferenceId: #require(run.inference?.id),
            content: "先确定发布范围，再验证真实使用流程，最后准备验收清单。",
            usage: .init(promptTokens: 1240, completionTokens: 186, totalTokens: 1426, cachedTokens: 640)), token: "")
        await fixture.api.seed(value)
        await fixture.api.setUsageRecords(try await engine.usage(id: value.id, runId: nil, cursor: nil, token: "").items)
        await fixture.model.select(value.id)
        #expect(fixture.model.hasUsageRecords && !fixture.model.isSignedIn)
        let missing = try await engine.send(conversationId: "local-missing", request: .init(
            id: "question", deviceId: "device", text: "Explain the plan", tools: [], modelRef: profile.reference), token: "")
        let missingRun = try #require(missing.run)
        let missingValue = try await engine.inferenceResult(conversationId: missing.id, request: .init(
            runId: missingRun.id, deviceId: missingRun.deviceId, inferenceId: #require(missingRun.inference?.id),
            content: "The model did not return token usage."), token: "")
        await fixture.api.seed(missingValue)
        await fixture.api.setUsageRecords(try await engine.usage(id: missing.id, runId: nil, cursor: nil, token: "").items)
        await fixture.model.select(missing.id)
    }

    @Test func nativeWheelScrollsTheModelList() async throws {
        try await SettingsBehaviorTestSupport.withFixture { settings in
            let library = AskModelLibrary(defaults: settings.defaults, automaticallyLoadsCatalog: false)
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let model = StudioViewModel(settingsStore: settings, historyStore: FileHistoryStore(baseDir: root),
                                        initialSection: .models, modelLibrary: library)
            model.selectModelPageTab(.language)
            try await SettingsBehaviorTestSupport.withWindow(StudioView(viewModel: model), width: 1200, height: 420,
                                                              nativeWindow: true) { _, host in
                @MainActor func scrollViews(_ view: NSView) -> [NSScrollView] {
                    ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews($0) }
                }
                @MainActor func overflow(_ view: NSScrollView) -> CGFloat {
                    (view.documentView?.bounds.height ?? 0) - view.contentSize.height
                }
                try await SettingsBehaviorTestSupport.wait {
                    scrollViews(host).contains { overflow($0) > 50 }
                }
                let scroll = try #require(scrollViews(host).max { overflow($0) < overflow($1) })
                let document = try #require(scroll.documentView)
                let clip = scroll.contentView
                let middle = document.bounds.minY + overflow(scroll) / 2
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: middle))
                scroll.reflectScrolledClipView(clip)
                try await Task.sleep(for: .milliseconds(100))
                let initial = clip.bounds.minY
                let height = document.bounds.height
                for _ in 0..<12 {
                    let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                        wheelCount: 1, wheel1: clip.isFlipped ? -30 : 30, wheel2: 0, wheel3: 0))
                    scroll.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
                    try await Task.sleep(for: .milliseconds(16))
                    #expect(abs(document.bounds.height - height) < 1)
                }
                #expect(clip.bounds.minY != initial, "Mouse wheel must move the model settings list")
            }
        }
    }

}

private final class AskWindowActivationPolicy: ActivationPolicyControlling {
    var currentActivationPolicy: NSApplication.ActivationPolicy = .accessory
    func applyActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        currentActivationPolicy = policy
    }
}
