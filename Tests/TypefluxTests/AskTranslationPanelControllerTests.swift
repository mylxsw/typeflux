import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Translation panel native UI", .exclusiveUIState)
@MainActor
struct AskTranslationPanelControllerTests {
    private func event(_ window: NSWindow, key: UInt16, flags: NSEvent.ModifierFlags = [],
                       repeatKey: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: "",
                         charactersIgnoringModifiers: "",
                         isARepeat: repeatKey, keyCode: key)!
    }

    @Test func `native window is nonactivating key capable bounded and handles the keyboard`() async throws {
        _ = NSApplication.shared
        let fixture = TranslationPanelFixture()
        defer { fixture.clean() }
        let model = fixture.model
        let controller = AskTranslationPanelController(model: model)
        model.open(source: .input)
        model.text = "A full source sentence."
        controller.present()
        let window = try #require(controller.presentedWindow)
        #expect(window.styleMask.contains(.nonactivatingPanel) && window.canBecomeKey && !window.canBecomeMain)
        #expect(!window.hidesOnDeactivate)
        #expect(try #require(window.screen?.visibleFrame.contains(window.frame)))

        model.pinned = true
        #expect(controller.handleKeyDown(event(window, key: 36)))
        await model.waitForTranslation()
        #expect(controller.handleKeyDown(event(window, key: 125, flags: .command)))
        #expect(model.output?.selectedItem == 1)
        #expect(controller.handleKeyDown(event(window, key: 126, flags: .command)))
        #expect(controller.handleKeyDown(event(window, key: 8, flags: .command)))
        #expect(fixture.copied.last == "Device answer")
        #expect(controller.handleKeyDown(event(window, key: 18, flags: .command)))
        #expect(controller.handleKeyDown(event(window, key: 35, flags: .command, repeatKey: true)))
        #expect(model.pinned)
        #expect(controller.handleKeyDown(event(window, key: 35, flags: .command)))
        #expect(!model.pinned)
        model.pinned = true
        #expect(controller.handleKeyDown(event(window, key: 48)))
        await model.waitForTranslation()
        #expect(controller.handleKeyDown(event(window, key: 1, flags: [.command, .shift])))
        await model.waitForTranslation()
        #expect(controller.handleKeyDown(event(window, key: 36, flags: .option)))
        model.history.record("Recalled")
        (window.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(controller.handleKeyDown(event(window, key: 126)))
        #expect(controller.handleKeyDown(event(window, key: 51, flags: .command)))
        #expect(model.text.isEmpty)
        controller.refreshLayout()
        #expect(controller.handleKeyDown(event(window, key: 125)))
        #expect(!controller.handleKeyDown(event(window, key: 36, flags: .shift)))
        let unrelated = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        unrelated.isReleasedWhenClosed = false
        #expect(!controller.handleKeyDown(event(unrelated, key: 53)))
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: unrelated))
        #expect(controller.isPresented)
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))
        #expect(fixture.defaults.dictionary(forKey: "ask.translation.panel.origin") != nil)
        controller.refreshLayout()
        controller.focus()
        #expect(controller.handleKeyDown(event(window, key: 53)))
        #expect(!controller.isPresented)
        #expect(!controller.handleKeyDown(event(window, key: 53)))
        unrelated.close()
    }

}

extension AskTranslationPanelControllerTests {
    @Test func `command P moves the real launcher preview into A pinned panel without sending AI`() async throws {
        _ = NSApplication.shared
        let fixture = TranslationPanelFixture()
        defer { fixture.clean() }
        let ask = try AskTestFixture(authenticated: false)
        let launcher = AskConversationWindowController(settings: fixture.settings, model: ask.model)
        defer { launcher.dismissLauncher(); ask.model.resetSession() }
        let panel = AskTranslationPanelController(model: fixture.model)
        let entry = AskTranslationPanelCoordinator(model: fixture.model, controller: panel,
                                                   injector: TranslationPanelInjector(),
                                                   recognizer: TranslationPanelRecognizer())
        ask.model.onMoveTranslationToPanel = { session, close in entry.moveFromLauncher(session, closeLauncher: close) }
        var prepared = false
        launcher.showLauncher(then: { prepared = true })
        try await ask.wait { prepared }
        let session = AskPluginSession(plugins: [fixture.model.plugin]) { AskTranslatePlugin.keywords }
        session.debounce = .zero
        ask.model.plugins = session
        ask.model.launcherDraft.text = "The source from the launcher."
        session.enter(AskTranslatePlugin.keywords[0])
        session.update(text: ask.model.launcherDraft.text, selection: nil, language: .english)
        try await ask.wait { session.output?.translation != nil }
        let window = try #require(launcher.launcherWindow)
        NSApp.sendEvent(event(window, key: 35, flags: .command))
        #expect(panel.isPresented && fixture.model.pinned && fixture.model.source == .launcher)
        #expect(fixture.model.text == "The source from the launcher." && fixture.ai.requests.isEmpty)
        #expect(!window.isVisible)
    }
}

extension AskTranslationPanelControllerTests {
    @Test func `moving the current result scrolls inside the height limit`() async throws {
        _ = NSApplication.shared
        let fixture = TranslationPanelFixture()
        defer { fixture.clean() }
        var settings = fixture.settings.askTranslationSettings
        settings.maxHeight = .sixty
        fixture.settings.askTranslationSettings = settings
        let model = fixture.model
        let rows = (0 ..< 14).map { index in
            AskTranslationResult(service: .ai(id: "row.\(index)"), name: "AI \(index)",
                                 state: .done(String(repeating: "A paragraph of translated text. ", count: 8)))
        }
        try model.importLauncher(.init(
            body: #require(rows[0].text),
            original: "A source sentence.",
            meta: [],
            source: "AI",
            actions: [],
            translation: .init(results: rows, source: "en", target: "fr", interface: .english,
                               submitted: true, isLookup: false)
        ))
        let controller = AskTranslationPanelController(model: model)
        controller.present()
        let window = try #require(controller.presentedWindow)
        try await Task.sleep(for: .milliseconds(150))
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        let content = try #require(window.contentView)
        let scroll = try #require(scrollViews(content).first {
            ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 50
        })
        let before = scroll.contentView.bounds.origin.y
        model.moveSelection(13)
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.output?.selectedItem == 13)
        #expect(scroll.contentView.bounds.origin.y != before)

    }
}
