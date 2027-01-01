import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct WindowHotkeyTests {
    private let modifiers = NSEvent.ModifierFlags([.control, .option]).rawValue

    @Test func preferencesAndAssignmentsPersistAcrossStores() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            #expect(settings.windowManagementEnabled)
            #expect(settings.windowManagementGap == 0)
            #expect(settings.windowShortcutRepeat == .cycle)
            #expect(settings.windowHotkeys.isEmpty)
            settings.windowManagementGap = -2
            #expect(settings.windowManagementGap == 0)
            settings.windowManagementGap = 3
            #expect(settings.windowManagementGap == 2)
            settings.windowManagementGap = 41
            settings.windowShortcutRepeat = .display
            let binding = HotkeyBinding(keyCode: 123, modifierFlags: modifiers)
            settings.setWindowHotkey(binding, for: .leftHalf)
            settings.windowManagementEnabled = false
            let reloaded = SettingsStore(defaults: defaults)
            #expect(!reloaded.windowManagementEnabled)
            #expect(reloaded.windowManagementGap == 40)
            #expect(reloaded.windowShortcutRepeat == .display)
            #expect(reloaded.storedHotkeyAssignments[.window(.leftHalf)] == binding)
            #expect(reloaded.hotkeyAssignments[.window(.leftHalf)] == nil)
            #expect(EventTapHotkeyService.shortcutBindings(in: reloaded)[.window(.leftHalf)] == nil)
            reloaded.windowManagementEnabled = true
            #expect(EventTapHotkeyService.shortcutBindings(in: reloaded)[.window(.leftHalf)] == binding)
            reloaded.setWindowHotkey(nil, for: .leftHalf)
            #expect(reloaded.windowHotkeys.isEmpty)
        }
    }

    @Test func presetsSkipExistingBindingsAndBothKindsOfOccupation() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let existing = HotkeyBinding(keyCode: 4, modifierFlags: modifiers)
            settings.setWindowHotkey(existing, for: .leftHalf)
            settings.setHotkey(.init(keyCode: 124, modifierFlags: modifiers), for: .openChat)
            settings.applyWindowHotkeyPresets { $0.keyCode != 126 }
            #expect(settings.windowHotkeys.count == 9)
            #expect(settings.windowHotkeys[.leftHalf] == existing)
            #expect(settings.windowHotkeys[.rightHalf] == nil && settings.windowHotkeys[.topHalf] == nil)
            #expect(settings.windowHotkeys[.restore]?.keyCode == 51)
            let assigned = settings.windowHotkeys
            settings.applyWindowHotkeyPresets { $0.keyCode != 126 }
            #expect(settings.windowHotkeys == assigned)
        }
    }

    @Test func recordingRulesAndConflictOwnersAreShared() {
        let chord = HotkeyBinding(keyCode: 123, modifierFlags: modifiers)
        let assignments: [HotkeyTarget: HotkeyBinding] = [.window(.leftHalf): chord]
        #expect(HotkeyConflictChecker.check(chord, for: .window(.rightHalf), among: assignments).problem
            == .taken(.window(.leftHalf)))
        #expect(HotkeyConflictChecker.check(chord, for: .action(.openChat), among: assignments).problem
            == .taken(.window(.leftHalf)))
        let system = HotkeyBinding(keyCode: 123, modifierFlags: NSEvent.ModifierFlags.control.rawValue)
        let result = HotkeyConflictChecker.check(system, for: .window(.leftHalf), among: assignments)
        #expect(result.canSave && result.overridesSystemShortcut)
        let bare = HotkeyBinding(keyCode: 0, modifierFlags: 0)
        #expect(HotkeyConflictChecker.check(bare, for: .window(.leftHalf), among: [:]).problem == .needsModifier)
        let functionKey = HotkeyBinding(keyCode: 122, modifierFlags: 0)
        #expect(HotkeyConflictChecker.check(functionKey, for: .window(.leftHalf), among: [:]).canSave)
    }

    private func withDefaults(_ body: (UserDefaults) -> Void) throws {
        let name = "WindowHotkeyTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }
}
