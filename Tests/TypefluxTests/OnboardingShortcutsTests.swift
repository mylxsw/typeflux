import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct OnboardingShortcutsTests {
    private typealias UI = SettingsBehaviorTestSupport

    @Test func `settings are live and rejected conflicts preserve the previous binding`() async throws {
        try await UI.withFixture { settings in
            let session = OnboardingViewModel(settingsStore: settings, onComplete: {})
            let model = OnboardingShortcutsModel(session: session, systemReader: { .none })
            let candidate = HotkeyBinding(keyCode: 15, modifierFlags: NSEvent.ModifierFlags.option.rawValue)
            #expect(model.apply(candidate, to: .action(.translate), recorded: true))
            #expect(settings.actionHotkeys[.translate] == candidate)
            #expect(!model.apply(candidate, to: .builtIn(.screenshot), recorded: true))
            #expect(model.conflict(.builtIn(.screenshot)) != nil)
            #expect(settings.screenshotHotkey != candidate)
            #expect(!model.apply(.rightCommandActivation, to: .builtIn(.persona), recorded: true))
            let unmodified = HotkeyBinding(keyCode: 0, modifierFlags: 0)
            let accepted = model.apply(unmodified, to: .action(.translate), recorded: true)
            #expect(!accepted)
            #expect(settings.actionHotkeys[.translate] == candidate)
            #expect(model.errors[.action(.translate)] == OnboardingShortcutsModel.text("needsModifier"))
            #expect(model.apply(nil, to: .action(.translate)))
            #expect(settings.actionHotkeys[.translate] == nil)
            model.restore(.action(.translate))
            #expect(model.conflict(.action(.translate)) == nil)
            settings.askHotkey = .defaultHistory
            settings.historyHotkey = .defaultAsk
            settings.setHotkey(candidate, for: .openNotes)
            model.restoreAll()
            #expect(settings.actionHotkeys[.openNotes] == candidate)
            #expect(!model.apply(candidate, to: .action(.translate)))
            #expect(model.errors[.action(.translate)]?.contains(AppHotkeyAction.openNotes.title) == true)
            model.restore(.action(.translate))
            for key in BuiltInHotkey.allCases {
                #expect(settings.hotkey(key) == key.defaultBinding)
            }
            #expect(settings.actionHotkeys[.ring] == RingConfiguration.defaultHotkey)
            #expect(model.binding(.builtIn(.ask)) == .defaultAsk)
            session.currentStep = .shortcuts
            model.useDefaults()
            #expect(session.currentStep == .try)
        }
    }

    @Test func `presets move standard auxiliary chords and reject outside owners atomically`() async throws {
        try await UI.withFixture { settings in
            let session = OnboardingViewModel(settingsStore: settings, onComplete: {})
            let model = OnboardingShortcutsModel(session: session, systemReader: { .none })
            model.restoreAll()
            model.preset(.rightCommand)
            #expect(settings.activationHotkey == .rightCommandActivation)
            #expect(settings.askHotkey == .rightCommandAsk)
            #expect(settings.auxiliaryHotkey?.signature == HotkeyBinding.auxiliaryChord(baseKeyCode: 54).signature)
            model.preset(.rightOption)
            #expect(settings.activationHotkey == .rightOptionActivation)
            #expect(settings.auxiliaryHotkey?.signature == HotkeyBinding.auxiliaryChord(baseKeyCode: 61).signature)
            model.preset(nil)
            #expect(settings.activationHotkey == .defaultActivation)
            #expect(settings.auxiliaryHotkey?.signature == HotkeyBinding.defaultAuxiliary.signature)
            settings.setHotkey(.rightCommandActivation, for: .ring)
            model.refresh()
            model.preset(.rightCommand)
            #expect(settings.activationHotkey == .defaultActivation)
            #expect(settings.askHotkey == .defaultAsk)
            #expect(model.errors[.builtIn(.activation)] != nil)
            settings.setHotkey(nil, for: .ring)
            settings.auxiliaryHotkey = nil
            model.preset(.rightOption)
            #expect(settings.auxiliaryHotkey == nil)
            let custom = HotkeyBinding(keyCode: 15, modifierFlags: NSEvent.ModifierFlags.option.rawValue)
            settings.auxiliaryHotkey = custom
            model.preset(.rightCommand)
            #expect(settings.auxiliaryHotkey == custom)
        }
    }

    @Test func `system conflicts refresh and alternatives respect every owner`() async throws {
        try await UI.withFixture { settings in
            var system = SystemSymbolicHotkeys(enabled: [.init(
                keyCode: 49,
                modifierFlags: NSEvent.ModifierFlags.command.rawValue
            )])
            let session = OnboardingViewModel(settingsStore: settings, onComplete: {})
            let model = OnboardingShortcutsModel(session: session, systemReader: { system })
            settings.askHotkey = .init(keyCode: 49, modifierFlags: NSEvent.ModifierFlags.command.rawValue)
            model.refresh()
            #expect(model.conflict(.builtIn(.ask))?.contains("Spotlight") == true)
            #expect(model.canOfferAlternative)
            settings.setHotkey(model.alternative, for: .translate)
            model.refresh()
            #expect(!model.canOfferAlternative)
            settings.setHotkey(nil, for: .translate)
            #expect(model.apply(model.alternative, to: .builtIn(.ask)))
            #expect(!model.canOfferAlternative)
            system = .none
            model.refresh()
            #expect(model.conflict(.builtIn(.ask)) == nil)
            session.isGlobeKeyReady = false
            settings.activationHotkey = .defaultActivation
            model.shortcuts.reload()
            #expect(model.isGlobeConflict(.builtIn(.activation)))
            #expect(!model.isGlobeConflict(.builtIn(.auxiliary)))
            settings.askHotkey = HotkeyBinding(keyCode: HotkeyBinding.functionKeyCode,
                                               modifierFlags: NSEvent.ModifierFlags.function.rawValue, pressCount: 2)
            model.shortcuts.reload()
            #expect(model.isGlobeConflict(.builtIn(.ask)))
            #expect(model.conflictCount > 0)
            model.startRecording(.action(.translate))
            #expect(model.isBusy && model.recordingTarget == .action(.translate))
            model.stopRecording()
            #expect(!model.recorder.isRecording && !model.isBusy && model.recordingTarget == nil)
        }
    }

    @Test func `recorded callbacks save and cancel without leaving a busy page`() async throws {
        try await UI.withFixture { settings in
            let session = OnboardingViewModel(settingsStore: settings, onComplete: {})
            var opened = false
            let model = OnboardingShortcutsModel(
                session: session,
                systemReader: { .none },
                openKeyboardSettings: { opened = true }
            )
            model.openGuide()
            #expect(opened && model.guideVisible)
            model.startRecording(.action(.translate))
            #expect(model.recorder.processRecordedEvent(eventType: .keyDown, keyCode: 15,
                                                        modifierFlags: NSEvent.ModifierFlags.option.rawValue,
                                                        isRepeat: false))
            #expect(settings.actionHotkeys[.translate]?.keyCode == 15)
            #expect(!model.isBusy)
            model.startRecording(.builtIn(.auxiliary))
            #expect(model.recorder.processRecordedEvent(
                eventType: .keyDown,
                keyCode: 53,
                modifierFlags: 0,
                isRepeat: false
            ))
            #expect(!model.isBusy && model.recordingTarget == nil)
            #expect(model.describe(.gesture) == OnboardingShortcutsModel.text("needsModifier"))
        }
    }

    @Test func `escape cancels either capture mode without saving`() {
        for auxiliary in [false, true] {
            let recorder = HotkeyRecorder()
            var cancelled = false
            var saved = false
            recorder.start(supportsAuxiliaryBindings: auxiliary, onCancel: { cancelled = true }) { _ in saved = true }
            #expect(recorder.processRecordedEvent(eventType: .keyDown, keyCode: 53, modifierFlags: 0, isRepeat: false))
            #expect(cancelled && !saved && !recorder.isRecording)
            recorder.stop()
        }
    }

    @Test func `preset checkmarks compare physical bindings rather than persisted identities`() async throws {
        try await UI.withFixture { settings in
            let session = OnboardingViewModel(settingsStore: settings, onComplete: {})
            let model = OnboardingShortcutsModel(session: session, systemReader: { .none })
            for (index, preset) in [HotkeyBinding.defaultActivation, .rightCommandActivation, .rightOptionActivation]
                .enumerated() {
                settings.activationHotkey = HotkeyBinding(keyCode: preset.keyCode, modifierFlags: preset.modifierFlags)
                model.refresh()
                let actions = model.menuActions(.builtIn(.activation))
                for position in 0 ..< 3 {
                    guard case let .toggle(_, isOn, _, _) = actions[position] else {
                        Issue.record("Expected a voice preset toggle")
                        continue
                    }
                    #expect(isOn == (position == index))
                }
            }
        }
    }

    @Test func `menus expose presets and recording reset clear for every card`() async throws {
        try await UI.withFixture { settings in
            let session = OnboardingViewModel(settingsStore: settings, onComplete: {})
            let model = OnboardingShortcutsModel(session: session, systemReader: { .none })
            model.restoreAll()
            for target in OnboardingShortcutsModel.targets {
                let menu = TFMenuAction.entries(model.menuActions(target))
                #expect(menu.handlers.count == (target == .builtIn(.activation) ? 6 : 3))
                for handler in menu.handlers {
                    handler()
                }
                #expect(model.binding(target) == nil)
                #expect(!model.isBusy)
            }
        }
    }
}

private final class OnboardingShortcutsGlobeReader: GlobeKeyPreferenceReading {
    var usage: GlobeKeyUsage = .showEmojiAndSymbols
    func currentUsage() -> GlobeKeyUsage? {
        usage
    }
}
