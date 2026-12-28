import AppKit
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct WindowLauncherTests {
    @Test func searchesBothLanguagesAndDispatchesTheCapturedTarget() throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let settings = model.modelLibrary.settings
        let manager = WindowManagerSpy()
        model.windowManager = manager
        model.launcherWindowTarget = manager.captureLauncherTarget(pid: 42)
        model.confirmSystemCommand = { _ in
            Issue.record("Window commands must not request system command confirmation")
            return false
        }
        let binding = HotkeyBinding(keyCode: 123, modifierFlags: NSEvent.ModifierFlags([.control, .option]).rawValue)
        settings.setWindowHotkey(binding, for: .leftHalf)
        let entries = model.typingLauncherSearchEntries(language: .japanese)
        #expect(entries.count(where: { $0.windowAction != nil }) == 19)
        let english = try #require(AskLauncherSearchEntry.search(entries, text: "left half").first)
        let chinese = try #require(AskLauncherSearchEntry.search(entries, text: "左半屏").first)
        #expect(english == chinese && english.windowAction == .leftHalf)
        #expect(english.shortcutLabel == HotkeyFormat.display(binding))
        #expect(model.enterLauncherSearchEntry(english, run: true) == .close)
        #expect(manager.requests.count == 1)
        #expect(manager.requests.first?.0 == .leftHalf && manager.requests.first?.1 == manager.token)
        #expect(!model.plugins.isActive)

        settings.windowManagementEnabled = false
        #expect(model.typingLauncherSearchEntries(language: .japanese).allSatisfy { $0.windowAction == nil })
        #expect(model.enterLauncherSearchEntry(english, run: true) == .stay)
        #expect(manager.requests.count == 1)
    }

    private final class WindowManagerSpy: WindowManaging {
        let token = UUID()
        var requests: [(WindowAction, UUID?)] = []

        func captureLauncherTarget(pid: pid_t?) -> UUID { token }

        func perform(_ action: WindowAction, launcherTarget: UUID?) {
            requests.append((action, launcherTarget))
        }

        func performShortcut(_ action: WindowAction, pid: pid_t?) {}
    }
}
