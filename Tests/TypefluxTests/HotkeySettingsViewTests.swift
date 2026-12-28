import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct HotkeySettingsViewTests {
    private let binding = HotkeyBinding(
        keyCode: 15,
        modifierFlags: UInt(NSEvent.ModifierFlags.control.union(.option).rawValue)
    )

    @Test func `feature triggers share bindings and reject occupied keys`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { store in
            let model = HotkeySettingsModel(settingsStore: store, workflows: .shared)
            #expect(model.setHotkey(binding, for: BuiltInHotkey.ask) == nil)
            #expect(store.askHotkey == binding)
            #expect(model.row(for: .builtIn(.ask))?.binding == binding)
            #expect(model.setHotkey(binding, for: AppHotkeyAction.openChat) != nil)
            #expect(store.actionHotkeys[.openChat] == nil)
            store.setHotkey(nil, for: BuiltInHotkey.ask)
            #expect(model.setHotkey(binding, for: AppHotkeyAction.openChat) == nil)
            #expect(model.row(for: .action(.openChat))?.binding == binding)
            #expect(model.setHotkey(binding, for: BuiltInHotkey.ask) != nil)
            #expect(store.askHotkey == nil)
        }
    }

}
