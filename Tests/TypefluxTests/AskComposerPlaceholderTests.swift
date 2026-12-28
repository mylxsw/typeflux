import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask composer IME placeholder", .serialized, .exclusiveUIState)
@MainActor
struct AskComposerPlaceholderTests {
    init() {
        let previousStore = KeychainTokenStore.useInMemoryStoreForTesting
        KeychainTokenStore.useInMemoryStoreForTesting = true
        _ = AuthState.shared
        KeychainTokenStore.useInMemoryStoreForTesting = previousStore
    }

    private func editor(in view: NSView) -> AskComposerTextView.Editor? {
        (view as? AskComposerTextView.Editor) ?? view.subviews.lazy.compactMap(editor(in:)).first
    }

    private func settle(_ view: NSView) async throws {
        for _ in 0..<5 {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func markedTextOnlyUpdatesTheDraftOnCommit() async throws {
        _ = NSApplication.shared
        let oldLanguage = AppLocalization.shared.language
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        defer { AppLocalization.shared.setLanguage(oldLanguage) }
        for launcher in [true, false] {
            let fixture = try AskTestFixture(authenticated: false)
            fixture.model.appIndex = AskTestAppIndex([])
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 360),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: VStack {
                AskComposer(model: fixture.model, launcher: launcher)
                Spacer(minLength: 0)
            }.padding(20))
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
            defer { window.close(); fixture.model.resetSession() }
            try await settle(host)
            let editor = try #require(self.editor(in: host))
            #expect(!editor.placeholder.isEmpty)
            #expect(editor.showsPlaceholder)
            func draft() -> String { launcher ? fixture.model.launcherDraft.text : fixture.model.draft.text }

            editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle(host)
            // This is the original failure: the draft is still empty while
            // the native editor is already drawing uncommitted pinyin.
            #expect(draft().isEmpty)
            #expect(editor.hasMarkedText())
            #expect(editor.string == "nihao")
            #expect(!editor.showsPlaceholder)
            editor.insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle(host)
            #expect(draft() == "你好")
            #expect(!editor.hasMarkedText())
            #expect(!editor.showsPlaceholder)

            editor.selectAll(nil)
            editor.deleteBackward(nil)
            try await settle(host)
            #expect(draft().isEmpty)
            #expect(editor.showsPlaceholder)

            editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.unmarkText()
            try await settle(host)
            #expect(draft().isEmpty)
            #expect(editor.string.isEmpty)
            #expect(!editor.hasMarkedText())
            #expect(editor.showsPlaceholder)
        }
    }

}
