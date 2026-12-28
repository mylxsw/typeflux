import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// GUL-464: what a new conversation fixes before its first message sits on the new
/// page (the chat/work switch and the storage menu under the composer); the
/// composer keeps only what can change mid-conversation.
@Suite("Ask new conversation page", .serialized, .exclusiveUIState)
@MainActor
struct AskNewConversationBarTests {
    // MARK: - Pure rules

    @Test func storageFollowsTemporarySignInAndChoice() {
        #expect(AskNewConversationBar.storage(temporary: true, signedIn: true, local: true) == .temporary)
        #expect(AskNewConversationBar.storage(temporary: true, signedIn: false, local: false) == .temporary)
        #expect(AskNewConversationBar.storage(temporary: false, signedIn: false, local: false) == .localOnly)
        #expect(AskNewConversationBar.storage(temporary: false, signedIn: true, local: true) == .choice(.local))
        #expect(AskNewConversationBar.storage(temporary: false, signedIn: true, local: false) == .choice(.cloud))
    }

    // MARK: - Rendering

    private func host<V: View>(_ view: V, size: NSSize = NSSize(width: 760, height: 160)) -> NSWindow {
        _ = NSApplication.shared
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.orderFront(nil)
        return window
    }

    private func settle(_ window: NSWindow) async throws {
        for _ in 0 ..< 15 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func find(_ identifier: String, in window: NSWindow) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func walk(_ node: Any) -> NSObject? {
            guard let object = node as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return nil }
            if object.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               object.value(forKey: "accessibilityIdentifier") as? String == identifier { return object }
            guard object.responds(to: NSSelectorFromString("accessibilityChildren")) else { return nil }
            for child in object.value(forKey: "accessibilityChildren") as? [Any] ?? [] {
                if let found = walk(child) { return found }
            }
            return nil
        }
        return walk(window)
    }

    private func press(_ identifier: String, in window: NSWindow) throws {
        let element = try #require(find(identifier, in: window), "Missing \(identifier)")
        _ = element.perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    @Test func chatBarLeavesMemoryInPlusMenuAndOffersStorageChoice() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession(); AskGlassMenuPresenter.shared.hide() }
        fixture.model.setConversationKind(.chat, launcher: false)
        fixture.model.draft.memory = AskMemory(global: "short")
        let window = host(AskNewConversationBar(model: fixture.model))
        defer { window.close() }
        try await settle(window)
        #expect(find("ask.newConversation.folders", in: window) == nil, "A chat works in no folder")
        #expect(find("ask.newConversation.memory", in: window) == nil)
        #expect(!fixture.model.memorySwitchedOff(launcher: false))

        try press("ask.newConversation.storage", in: window)
        try await fixture.wait { AskGlassMenuPresenter.shared.panel?.isVisible == true }
        let panel = try #require(AskGlassMenuPresenter.shared.panel)
        try await fixture.wait { self.find("ask.newConversation.storage.local", in: panel) != nil }
        try press("ask.newConversation.storage.local", in: panel)
        try await fixture.wait { fixture.model.storesLocally(launcher: false) }
    }

    @Test func workBarNamesFoldersAndOpensTheirList() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession(); AskGlassMenuPresenter.shared.hide() }
        fixture.model.setConversationKind(.work, launcher: false)
        let window = host(AskNewConversationBar(model: fixture.model))
        defer { window.close() }
        try await settle(window)
        try press("ask.newConversation.folders", in: window)
        try await fixture.wait { AskGlassMenuPresenter.shared.panel?.isVisible == true }
        let panel = try #require(AskGlassMenuPresenter.shared.panel)
        try await fixture.wait { self.find("ask.env.addFolder", in: panel) != nil }
        #expect(find("ask.env.mode.yolo", in: panel) == nil, "Permission stays in the composer")
    }

    @Test(arguments: [false, true], [AskStorageKind.local, .temporary])
    func storageMenuSwitchesBothWaysWithoutClearingTheDraft(signedIn: Bool, destination: AskStorageKind) async throws {
        let fixture = try AskTestFixture(authenticated: signedIn)
        defer { fixture.model.resetSession(); AskGlassMenuPresenter.shared.hide() }
        var signIns = 0
        fixture.model.onSignIn = { signIns += 1 }
        fixture.model.draft.text = "Unsent question"
        fixture.model.chooseStorage(destination == .temporary ? .local : .temporary, launcher: false)
        let original = fixture.model.storageKind(launcher: false)
        let window = host(AskNewConversationBar(model: fixture.model))
        defer { window.close() }
        try await settle(window)
        try press("ask.newConversation.storage", in: window)
        try await fixture.wait { AskGlassMenuPresenter.shared.panel?.isVisible == true }
        let panel = try #require(AskGlassMenuPresenter.shared.panel)
        try await fixture.wait { self.find("ask.newConversation.storage.temporary", in: panel) != nil }
        #expect((find("ask.newConversation.storage.cloud", in: panel) != nil) == signedIn)
        #expect(find("ask.newConversation.storage.local", in: panel) != nil)
        #expect(fixture.model.storageKind(launcher: false) == original, "Opening the menu must not change storage")
        try press("ask.newConversation.storage." + String(describing: destination), in: panel)
        try await fixture.wait { fixture.model.storageKind(launcher: false) == destination }
        #expect(fixture.model.draft.text == "Unsent question")
        #expect(signIns == 0)
        try await fixture.wait { AskGlassMenuPresenter.shared.panel?.isVisible != true }
    }

    @Test func temporaryMenuCanChooseCloud() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession(); AskGlassMenuPresenter.shared.hide() }
        fixture.model.setTemporary(true, launcher: false)
        let window = host(AskNewConversationBar(model: fixture.model))
        defer { window.close() }
        try await settle(window)
        try press("ask.newConversation.storage", in: window)
        try await fixture.wait { AskGlassMenuPresenter.shared.panel?.isVisible == true }
        let panel = try #require(AskGlassMenuPresenter.shared.panel)
        try await fixture.wait { self.find("ask.newConversation.storage.cloud", in: panel) != nil }
        try press("ask.newConversation.storage.cloud", in: panel)
        try await fixture.wait { fixture.model.storageKind(launcher: false) == .cloud }
    }

    @Test(arguments: [CGFloat(600), 1100])
    func workspaceNewPageOffersTemporaryInTheBarButNotTheHeader(width: CGFloat) async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession(); AskGlassMenuPresenter.shared.hide() }
        let window = host(AskConversationView(model: fixture.model), size: NSSize(width: width, height: 760))
        defer { window.close() }
        try await settle(window)
        #expect(find("ask.newConversation.bar", in: window) != nil)
        #expect(find("ask.workspace.temporaryToggle", in: window) == nil)
        try press("ask.newConversation.storage", in: window)
        try await fixture.wait { AskGlassMenuPresenter.shared.panel?.isVisible == true }
        let panel = try #require(AskGlassMenuPresenter.shared.panel)
        try await fixture.wait { self.find("ask.newConversation.storage.temporary", in: panel) != nil }
        try press("ask.newConversation.storage.temporary", in: panel)
        try await fixture.wait { fixture.model.isTemporaryComposer(launcher: false) }

        fixture.model.draft.text = "Hello"
        fixture.model.submitDraft()
        try await fixture.wait { fixture.model.selectedId != nil }
        try await settle(window)
        #expect(find("ask.newConversation.bar", in: window) == nil)
        #expect(find("ask.workspace.temporaryToggle", in: window) == nil)

        try press("ask.workspace.new", in: window)
        try await fixture.wait { fixture.model.selectedId == nil }
        #expect(!fixture.model.isTemporaryComposer(launcher: false), "The compose button starts an ordinary one")
    }
}
