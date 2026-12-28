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

}
