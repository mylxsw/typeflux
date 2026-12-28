import AppKit
import Testing
@testable import Typeflux

@Suite("Launcher typing motion", .serialized, .exclusiveUIState)
@MainActor
struct AskLauncherMotionTests {
    init() {
        let previous = KeychainTokenStore.useInMemoryStoreForTesting
        KeychainTokenStore.useInMemoryStoreForTesting = true
        _ = AuthState.shared
        KeychainTokenStore.useInMemoryStoreForTesting = previous
    }

    private struct Element {
        let object: NSObject
        func value(_ key: String) -> Any? {
            object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
        }

        var frame: NSRect {
            (value("accessibilityFrame") as? NSValue)?.rectValue ?? .zero
        }
    }

    private func element(_ identifier: String, in window: NSWindow) throws -> Element {
        var seen = Set<ObjectIdentifier>()
        func find(_ node: Any) -> Element? {
            guard let object = node as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return nil }
            let item = Element(object: object)
            if item.value("accessibilityIdentifier") as? String == identifier { return item }
            for child in item.value("accessibilityChildren") as? [Any] ?? [] {
                if let result = find(child) { return result }
            }
            return nil
        }
        return try #require(find(window), "Missing launcher control: \(identifier)")
    }

    private func editor(in view: NSView) -> AskComposerTextView.Editor? {
        (view as? AskComposerTextView.Editor) ?? view.subviews.lazy.compactMap(editor(in:)).first
    }

    @Test func returnAndNumberShortcutsCannotRunTheDisplayedOldBatch() async throws {
        _ = NSApplication.shared
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let index = AskControlledSearchIndex()
        index.appSearch = { text in
            if text == "alph" { _ = gate.wait(timeout: .now() + 5) }
            return [.init(entry: AskTestAppIndex.app("Alpha"), score: 1)]
        }
        let fixture = try AskTestFixture()
        fixture.model.appIndex = index
        let controller = AskConversationWindowController(
            settings: fixture.model.modelLibrary.settings,
            model: fixture.model,
            dockVisibility: DockVisibilityController(app: AskMotionActivationPolicy()),
            launcherInputSource: AskMotionInputSource()
        )
        defer { controller.dismissLauncher(); fixture.model.resetSession() }
        controller.showLauncher()
        fixture.model.launcherDraft.text = "alpha"
        let window = try #require(controller.launcherWindow)
        let content = try #require(window.contentView)
        try await fixture.wait { !fixture.model.capturing && fixture.model.quickSearch.results?.apps.count == 1 }
        let editor = try #require(self.editor(in: content))
        editor.selectAll(nil)
        editor.insertText("alph", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await fixture.wait { fixture.model.quickSearch.pendingResults != nil }
        content.layoutSubtreeIfNeeded()
        #expect(editor.onCommandKey?(.enter) == true)
        #expect(editor.onCommandKey?(.number(1)) == true)
        #expect(window.isVisible, "an old app must not be opened and dismiss the launcher")
        #expect(await fixture.api.sends.isEmpty, "Return must not silently turn into Ask AI while searching")
        gate.signal()
        try await fixture
            .wait { fixture.model.quickSearch.pendingResults == nil && !fixture.model.quickSearch.isSearching }
    }
}

private final class AskMotionActivationPolicy: ActivationPolicyControlling {
    var currentActivationPolicy: NSApplication.ActivationPolicy = .accessory
    func applyActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        currentActivationPolicy = policy
    }
}

@MainActor
private struct AskMotionInputSource: AskLauncherInputSourceSelecting {
    func select(sourceID: String) {}
}
