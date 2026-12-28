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
            #expect(reloaded.hotkeyAssignments[.window(.leftHalf)] == binding)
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

    @Test func recorderDefersValidationAndStopsBeforeSaving() async {
        let recorder = HotkeyRecorder()
        defer { recorder.stop() }
        var attempts: [Int] = []
        var saved: HotkeyBinding?
        recorder.startChordRecording(onCancel: { Issue.record("Unexpected cancellation") }, accept: { binding in
            attempts.append(binding.keyCode)
            return binding.modifierFlags != 0
        }, onRecorded: { binding in
            #expect(!recorder.isRecording)
            saved = binding
        })

        #expect(recorder.processRecordedEvent(eventType: .keyDown, keyCode: kVK_ANSI_A,
                                              modifierFlags: 0, isRepeat: false))
        #expect(attempts.isEmpty)
        await nextMainQueueTurn()
        #expect(recorder.isRecording && attempts == [kVK_ANSI_A])

        #expect(recorder.processRecordedEvent(eventType: .keyDown, keyCode: kVK_LeftArrow,
                                              modifierFlags: modifiers, isRepeat: true))
        await nextMainQueueTurn()
        #expect(recorder.isRecording && attempts == [kVK_ANSI_A])

        #expect(recorder.processRecordedEvent(eventType: .keyDown, keyCode: kVK_LeftArrow,
                                              modifierFlags: modifiers | NSEvent.ModifierFlags.function.rawValue,
                                              isRepeat: false))
        #expect(saved == nil && recorder.isRecording)
        await nextMainQueueTurn()
        #expect(saved?.signature == HotkeyBinding(keyCode: kVK_LeftArrow, modifierFlags: modifiers).signature)
        #expect(!recorder.isRecording)
    }

    @Test func escapeAndStoppingDiscardPendingChordWork() async {
        let recorder = HotkeyRecorder()
        defer { recorder.stop() }
        var cancelled = false
        recorder.startChordRecording(onCancel: { cancelled = true }, accept: { _ in
            Issue.record("Cancelled recording validated a chord")
            return true
        }, onRecorded: { _ in Issue.record("Cancelled recording saved a chord") })
        _ = recorder.processRecordedEvent(eventType: .keyDown, keyCode: kVK_ANSI_A, modifierFlags: modifiers,
                                          isRepeat: false)
        #expect(recorder.processRecordedEvent(eventType: .keyDown, keyCode: kVK_Escape,
                                              modifierFlags: 0, isRepeat: false))
        #expect(!cancelled)
        await nextMainQueueTurn()
        #expect(!recorder.isRecording && cancelled)

        recorder.startChordRecording(onCancel: { Issue.record("Unexpected cancellation") }, accept: { _ in
            Issue.record("Stopped recording validated a chord")
            return true
        }, onRecorded: { _ in Issue.record("Stopped recording saved a chord") })
        _ = recorder.processRecordedEvent(eventType: .keyDown, keyCode: kVK_ANSI_A, modifierFlags: modifiers,
                                          isRepeat: false)
        recorder.stop()
        await nextMainQueueTurn()
        #expect(!recorder.isRecording)
    }

    private func nextMainQueueTurn() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    @Test func rejectedWindowRegistrationRecoversAfterItsOwnerReleasesIt() async throws {
        let flags = NSEvent.ModifierFlags([.command, .shift, .control, .option]).rawValue
        let binding = HotkeyBinding(keyCode: 80, modifierFlags: flags)
        let target = HotkeyTarget.window(.leftHalf)
        let pool = SystemHotkeyPool(name: "WindowHotkeyTests", beginShortcutTrace: { _ in nil })
        var blocker: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(binding.keyCode), SystemHotkeyPool.carbonModifierFlags(from: flags),
                                         EventHotKeyID(signature: 0x5754_4553, id: 1), GetApplicationEventTarget(),
                                         UInt32(kEventHotKeyExclusive), &blocker)
        try #require(status == noErr)
        defer {
            if let blocker { UnregisterEventHotKey(blocker) }
            pool.unregisterAll()
        }
        #expect(!SystemHotkeyPool.isWindowShortcutAvailable(binding))
        #expect(pool.register([target: binding]) == [target])
        let occupied = pool.retryWindowFailures()
        #expect(occupied == [.leftHalf])
        #expect(WindowManagementSettingsView.warningKeys(binding: binding, occupied: occupied.contains(.leftHalf))
            == ["window.occupied"])
        #expect(pool.registeredTargets.isEmpty)
        UnregisterEventHotKey(try #require(blocker))
        blocker = nil
        #expect(pool.retryWindowFailures().isEmpty)
        #expect(pool.registeredTargets == [target])

        var presses = 0
        pool.onPressed = { _ in presses += 1 }
        let id = try #require(pool.registrationID(of: target))
        #expect(pool.handlePressed(id: id))
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(presses == 1)
        #expect(pool.handleReleased(id: id))
        #expect(pool.handlePressed(id: id))
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(presses == 2)

        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.setWindowHotkey(binding, for: .leftHalf)
            settings.windowManagementEnabled = false
            pool.register(EventTapHotkeyService.shortcutBindings(in: settings).filter { $0.key == target })
            #expect(pool.registrationID(of: target) == nil)
            #expect(SystemHotkeyPool.isWindowShortcutAvailable(binding))
            #expect(settings.windowHotkeys[.leftHalf] == binding)
        }
    }

    private func withDefaults(_ body: (UserDefaults) -> Void) throws {
        let name = "WindowHotkeyTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }
}
