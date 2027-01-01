import Foundation
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct FeatureAvailabilityTests {
    @Test func newPreferencesDefaultOnAndLegacyOptOutsAreReadWithoutWriting() throws {
        try withDefaults { defaults in
            #expect(AppFeature.allCases.allSatisfy(FeatureAvailability(defaults: defaults).isEnabled))
            defaults.set(false, forKey: FeatureAvailability.legacyClipboardKey)
            defaults.set(false, forKey: FeatureAvailability.legacyWindowKey)
            let settings = SettingsStore(defaults: defaults)
            #expect(!settings.clipboardHistoryEnabled)
            #expect(!settings.windowManagementEnabled)
            #expect(defaults.object(forKey: FeatureAvailability.disabledKey) == nil)

            settings.clipboardHistoryEnabled = true
            #expect(defaults.bool(forKey: FeatureAvailability.legacyClipboardKey))
            defaults.set(false, forKey: FeatureAvailability.legacyClipboardKey)
            #expect(settings.clipboardHistoryEnabled, "The disable list wins over an obsolete projection")
            #expect(!settings.windowManagementEnabled)
        }
    }

    @Test func parentDisablesIndexWorkButRetainsItsPreferenceAndUnknownIDs() throws {
        try withDefaults { defaults in
            defaults.set(["futureFeature"], forKey: FeatureAvailability.disabledKey)
            let settings = SettingsStore(defaults: defaults)
            settings.askQuickFileSearchEnabled = true
            settings.setFeatureEnabled(false, for: .launcher)
            #expect(!settings.featureAvailability.isEnabled(.fileIndex))
            #expect(settings.askQuickFileSearchEnabled && !settings.fileIndexWorkEnabled)
            #expect(!settings.featureAvailability.disabledFeatures.contains(.fileIndex))

            settings.setFeatureEnabled(false, for: .fileIndex)
            settings.setFeatureEnabled(true, for: .launcher)
            #expect(!settings.featureAvailability.isRoleAvailable(.background))
            settings.setFeatureEnabled(true, for: .fileIndex)
            #expect(settings.fileIndexWorkEnabled)
            #expect(defaults.stringArray(forKey: FeatureAvailability.disabledKey) == ["futureFeature"])
        }
    }

    @Test func changingSeveralFeaturesPreservesDormantBindingsAndGroupsEachShortcutOnce() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let model = HotkeySettingsModel(settingsStore: settings, workflows: AskWorkflowStore(settings: settings))
            let key = HotkeyBinding(keyCode: 19, modifierFlags: 1_572_864)
            let translation = HotkeyTarget.action(.translate)
            let capture = HotkeyTarget.action(.screenshotTranslation)
            let keyword = KeywordHotkey(binding: .init(keyCode: 23, modifierFlags: 1_572_864),
                                        keyword: "fy", pluginID: "translate")
            settings.setHotkey(key, for: .screenshotTranslation)
            settings.keywordHotkeys = [keyword]

            settings.setFeaturesEnabled([.screenshot: false, .translation: false])
            #expect(model.disabledRows.values.flatMap { $0 }.filter { $0.target == capture }.count == 1)
            #expect(model.disabledRows[.translation]?.contains { $0.target == .keyword(keyword.id) } == true)
            #expect(!model.canEdit(capture) && !model.canEdit(.keyword(keyword.id)))
            #expect(settings.storedHotkeyAssignments[capture] == key)
            #expect(settings.hotkeyAssignments[capture] == nil)

            settings.setFeatureEnabled(true, for: .translation)
            settings.setHotkey(key, for: .translate)
            settings.setFeatureEnabled(true, for: .screenshot)
            let restored = try #require(model.activeRows.first { $0.target == capture })
            #expect(model.conflictingOwner(of: restored, among: settings.hotkeyAssignments) == translation)
            #expect(settings.hotkeyAssignments[translation] == key)
            #expect(settings.hotkeyAssignments[capture] == nil)
        }
    }

    @Test func rolesAndPermissionsDistinguishOptionalFeaturesAndSharedServices() {
        let disabled = FeatureAvailability(disabledFeatures: Set(AppFeature.allCases))
        #expect(FeatureRole.allCases.filter(disabled.isRoleAvailable) == [.host, .shortcuts, .settings, .help])
        #expect(AppFeature.notes.roles == [.notes, .wordBook])
        #expect(AppFeature.screenshot.requiredPermissions == [.screenRecording])
        #expect(AppFeature.voice.requiredPermissions == [.microphone, .accessibility])
        #expect(!disabled.permits(.init(destination: .background, action: "files.search")))
        #expect(!disabled.permits(.init(destination: .background, action: "ping")))
        #expect(disabled.permits(.init(destination: .background, action: "media.wait")))
    }

    @Test func screenshotTranslationCannotLaunchCaptureWhenTranslationIsDisabled() throws {
        let event = FeatureHotkeyEvent(name: "onShortcutRequested", target: .action(.screenshotTranslation))
        let payload = try JSONEncoder().encode(event)
        let command = FeatureCommand(destination: .screenshot, action: "hotkey", payload: payload)
        let unavailable = FeatureAvailability(disabledFeatures: [.translation])
        #expect(unavailable.isRoleAvailable(.screenshot))
        #expect(!unavailable.permits(command))
        #expect(FeatureAvailability().permits(command))
    }

    @Test(arguments: [FeatureRole.voice, .screenshot, .chat, .background])
    func disabledOwnerWaitsForWorkAndCancelsNegotiationOnReenable(role: FeatureRole) {
        let reason = FeatureRetirementReason.disabled
        #expect(!reason.allowsRetirement(role: role, available: false, blocked: true))
        #expect(reason.allowsRetirement(role: role, available: false, blocked: false))
        #expect(!reason.allowsRetirement(role: role, available: true, blocked: false))
    }

    @Test func retirementReasonPreservesRoutineVoiceAndScreenshotPolicies() throws {
        let routine = try FeatureRetirementReason(payload: Data())
        #expect(routine == .idle)
        #expect(try FeatureRetirementReason(payload: FeatureRetirementReason.disabled.payload) == .disabled)
        #expect(throws: FeatureRPC.Failure.invalidMessage) {
            try FeatureRetirementReason(payload: Data("invalid".utf8))
        }
        #expect(!routine.allowsRetirement(role: .voice, available: true, blocked: false))
        #expect(!routine.allowsRetirement(role: .screenshot, available: true, blocked: false))
        #expect(routine.allowsRetirement(role: .screenshot, available: true, blocked: false, needsCaptureRecovery: true))
        #expect(!FeatureRetirementReason.disabled.allowsRetirement(role: .host, available: false, blocked: false))
    }

    @Test func outstandingVoiceReleaseMatchesOnlyItsPhysicalKeyOrChord() {
        let function = HotkeyBinding.defaultActivation
        let auxiliary = HotkeyBinding.defaultAuxiliary
        let regular = HotkeyBinding(keyCode: 31, modifierFlags: function.modifierFlags)
        #expect(EventTapHotkeyService.releasesVoiceBinding(function, eventType: .flagsChanged, keyCode: 63, flags: 0))
        #expect(!EventTapHotkeyService.releasesVoiceBinding(function, eventType: .flagsChanged, keyCode: 63, flags: function.modifierFlags))
        #expect(!EventTapHotkeyService.releasesVoiceBinding(function, eventType: .flagsChanged, keyCode: 56, flags: 0))
        #expect(EventTapHotkeyService.releasesVoiceBinding(auxiliary, eventType: .flagsChanged, keyCode: 56, flags: function.modifierFlags))
        #expect(EventTapHotkeyService.releasesVoiceBinding(regular, eventType: .keyUp, keyCode: 31, flags: 0))
        #expect(!EventTapHotkeyService.releasesVoiceBinding(regular, eventType: .keyDown, keyCode: 31, flags: 0))
    }

    @Test func preferenceBroadcastDiffReportsTheSwitchAndStaysSilentOnRepeat() throws {
        try withDefaults { defaults in
            let writer = SettingsStore(defaults: defaults)
            let reader = SettingsStore(defaults: defaults)
            var changes = FeaturePreferenceChanges(defaults: reader.defaults)
            writer.setFeatureEnabled(false, for: .voice)
            #expect(changes.notifications(in: reader.defaults) == [.featureAvailabilityDidChange])
            #expect(!reader.featureAvailability.isRoleAvailable(.voice))
            #expect(changes.notifications(in: reader.defaults).isEmpty)
            writer.setFeatureEnabled(true, for: .voice)
            #expect(changes.notifications(in: reader.defaults) == [.featureAvailabilityDidChange])
            #expect(reader.featureAvailability.isRoleAvailable(.voice))
        }
    }

    @Test func disablingRingPreservesItsConfigurationAndReleasesItsShortcut() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.ringConfiguration.centerTitle = "Custom"
            settings.setHotkey(.init(keyCode: 18, modifierFlags: 1_572_864), for: .ring)
            let savedRing = defaults.data(forKey: "ring.configuration.json")
            let savedBinding = settings.actionHotkeys[.ring]
            settings.setFeatureEnabled(false, for: .ring)
            #expect(!settings.ringConfiguration.isUsable)
            #expect(EventTapHotkeyService.shortcutBindings(in: settings)[.action(.ring)] == nil)
            #expect(defaults.data(forKey: "ring.configuration.json") == savedRing)
            #expect(settings.actionHotkeys[.ring] == savedBinding)
            settings.setFeatureEnabled(true, for: .ring)
            #expect(settings.ringConfiguration.isUsable)
            #expect(EventTapHotkeyService.shortcutBindings(in: settings)[.action(.ring)] == savedBinding)
        }
    }

    @Test func effectiveTargetsApplyBothKeywordAndScreenshotTranslationDependencies() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let translation = HotkeyBinding(keyCode: 19, modifierFlags: 1_572_864)
            let keyword = KeywordHotkey(binding: .init(keyCode: 20, modifierFlags: 1_572_864),
                                        keyword: "fy", pluginID: "translate")
            settings.setHotkey(translation, for: .screenshotTranslation)
            settings.keywordHotkeys = [keyword]
            settings.setFeatureEnabled(false, for: .screenshot)
            #expect(EventTapHotkeyService.shortcutBindings(in: settings)[.action(.screenshotTranslation)] == nil)
            #expect(settings.hotkeyAssignments[.keyword(keyword.id)] != nil)
            settings.setFeatureEnabled(true, for: .screenshot)
            settings.setFeatureEnabled(false, for: .translation)
            #expect(settings.hotkeyAssignments[.action(.screenshotTranslation)] == nil)
            #expect(settings.hotkeyAssignments[.keyword(keyword.id)] == nil)
            settings.setFeatureEnabled(true, for: .translation)
            settings.setFeatureEnabled(false, for: .launcher)
            #expect(settings.hotkeyAssignments[.keyword(keyword.id)] == nil)
            let bindings = EventTapHotkeyService.shortcutBindings(in: settings)
            #expect(bindings[.action(.screenshotTranslation)] == translation)
        }
    }

    @Test func dictionaryKeywordDependsOnTheWordBook() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let keyword = KeywordHotkey(binding: .init(keyCode: 21, modifierFlags: 1_572_864),
                                        keyword: "dict", pluginID: AskTranslatePlugin.id)
            settings.keywordHotkeys = [keyword]
            settings.setFeatureEnabled(false, for: .translation)
            #expect(settings.hotkeyAssignments[.keyword(keyword.id)] != nil)
            settings.setFeatureEnabled(false, for: .notes)
            #expect(settings.hotkeyAssignments[.keyword(keyword.id)] == nil)
            #expect(settings.keywordHotkeys == [keyword])
        }
    }

    @Test func restoredShortcutYieldsToIncumbentAndReturnsWhenTheKeyIsFree() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let key = try #require(settings.historyHotkey)
            let history = HotkeyTarget.builtIn(.history)
            let translation = HotkeyTarget.action(.translate)
            settings.clipboardHistoryEnabled = false
            #expect(HotkeyConflictChecker.check(key, for: translation, among: settings.hotkeyAssignments).canSave)
            settings.setHotkey(key, for: .translate)
            settings.clipboardHistoryEnabled = true
            let reopened = SettingsStore(defaults: defaults)
            #expect(reopened.storedHotkeyAssignments[history] == key)
            #expect(reopened.hotkeyAssignments[history] == nil)
            #expect(EventTapHotkeyService.shortcutBindings(in: reopened)[translation] == key)
            let conflict = HotkeyConflictChecker.check(key, for: history, among: reopened.hotkeyAssignments)
            #expect(conflict.problem == .taken(translation))

            reopened.setHotkey(nil, for: .translate)
            #expect(reopened.hotkeyAssignments[history] == key)
        }
    }

    @Test func inactiveBuiltInCannotBlockTheDefaultAuxiliaryGesture() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.askHotkey = .defaultAuxiliary
            #expect(settings.auxiliaryHotkey == nil)
            settings.setFeatureEnabled(false, for: .launcher)
            #expect(settings.hotkeyAssignments[.builtIn(.auxiliary)] == .defaultAuxiliary)
        }
    }

    @Test func listenerIsNeededForHoldsAndModifierGestures() {
        let chord = HotkeyBinding.defaultAsk
        #expect(!EventTapHotkeyService.needsEventTap(holds: [nil], chords: [chord, nil], ring: chord))
        #expect(EventTapHotkeyService.needsEventTap(holds: [.defaultActivation], chords: [], ring: nil))
        #expect(EventTapHotkeyService.needsEventTap(holds: [], chords: [], ring: .defaultActivation))
        #expect(EventTapHotkeyService.needsEventTap(holds: [], chords: [.rightCommandAsk], ring: nil))
    }

    @Test func questionAndScreenshotDestinationsFollowEnabledFeatures() {
        var availability = FeatureAvailability()
        #expect(availability.questionDestination == .launcher)
        #expect(availability.screenshotDestination(for: .askAI) == .launcher)
        #expect(availability.screenshotDestination(for: .recognizeText) == .launcher)
        #expect(availability.screenshotDestination(for: .translate) == .translation)

        availability.setEnabled(false, for: .launcher)
        #expect(availability.questionDestination == .chat)
        #expect(availability.screenshotDestination(for: .askAI) == .chat)
        #expect(availability.screenshotDestination(for: .recognizeText) == nil)
        #expect(availability.screenshotDestination(for: .translate) == .translation)

        availability.setEnabled(false, for: .chat)
        availability.setEnabled(false, for: .translation)
        #expect(availability.questionDestination == nil)
        #expect(ScreenshotFollowUp.allCases.allSatisfy { availability.screenshotDestination(for: $0) == nil })

        availability.setEnabled(true, for: .launcher)
        #expect(availability.questionDestination == .launcher)
        #expect(availability.screenshotDestination(for: .askAI) == .launcher)
    }

    @Test func ringAndLauncherHideActionsWithDisabledDependencies() throws {
        var availability = FeatureAvailability(disabledFeatures: [.screenshot, .translation])
        let capture = RingActionKind.feature(.screenshotTranslation)
        let app = RingActionKind.app(bundleIdentifier: "com.example.app", name: "App")
        let translationKeyword = try #require(AskTranslatePlugin.keywords.first { $0.contains("fy") })
        let translate = RingActionKind.keyword(keyword: translationKeyword.keyword, pluginID: translationKeyword.pluginID)

        #expect(!availability.permitsRingAction(capture, keywords: []))
        #expect(!availability.permitsRingAction(translate, keywords: [translationKeyword]))
        #expect(!availability.permitsLauncherKeyword(translationKeyword))
        let translateResult = AskPluginAction(kind: .translate("Sample text"), title: "", symbol: "")
        let copyResult = AskPluginAction(kind: .copy("Sample text"), title: "", symbol: "")
        #expect(!availability.permitsLauncherAction(translateResult))
        #expect(availability.permitsLauncherAction(copyResult))
        #expect(availability.permitsRingAction(app, keywords: []))

        availability.setEnabled(true, for: .translation)
        #expect(availability.permitsLauncherAction(translateResult))
        #expect(availability.permitsRingAction(translate, keywords: [translationKeyword]))
        #expect(!availability.permitsRingAction(capture, keywords: []))
        availability.setEnabled(true, for: .screenshot)
        #expect(availability.permitsRingAction(capture, keywords: []))
        availability.setEnabled(false, for: .launcher)
        #expect(!availability.permitsRingAction(translate, keywords: [translationKeyword]))
        #expect(!availability.permitsRingAction(.feature(.screenshotText), keywords: []))
    }

    @Test func permissionUsageFollowsEachConsumerAndTheIndexParent() {
        var availability = FeatureAvailability(disabledFeatures: [.voice, .screenshot])
        #expect(availability.enabledFeatures(using: .microphone) == [.launcher, .chat])
        #expect(availability.enabledFeatures(using: .screenRecording) == [.chat])
        #expect(availability.enabledFeatures(using: .fullDiskAccess) == [.launcher, .fileIndex])
        availability.setEnabled(false, for: .chat)
        availability.setEnabled(false, for: .launcher)
        #expect(availability.enabledFeatures(using: .microphone).isEmpty)
        #expect(availability.enabledFeatures(using: .fullDiskAccess).isEmpty)
        availability.setEnabled(true, for: .launcher)
        #expect(availability.enabledFeatures(using: .fullDiskAccess) == [.launcher, .fileIndex])
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "feature-availability-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}

extension FeatureAvailabilityTests {
    @Test func deniedRoutesNeverUseLaunchBudgetAndEnablementRecoversFromFailure() async throws {
        let state = RouteAvailability()
        let supervisor = FeatureSupervisor(api: AskTestAPI(), cache: try AskConversationCache.inMemory(),
                                           auth: FeatureAuth.capture(),
                                           executableURL: URL(fileURLWithPath: "/nonexistent/typeflux-feature"),
                                           availability: { state.availability })
        let trace = ShortcutLatencyTrace(id: UUID(), feature: .screenshot, date: Date(), uptime: 1)
        let ping = FeatureCommand(destination: .screenshot, action: "ping", latency: trace)
        let sink = ShortcutLatency.EventSink { event in
            if event.stage == .spawnRequested { state.recordLaunch() }
        }

        await ShortcutLatency.$eventSink.withValue(sink) {
            for _ in 0..<4 {
                await #expect(throws: FeatureRPC.Failure.unavailable) { try await supervisor.route(ping) }
            }
            #expect(state.launchCount == 0)
            state.setScreenshotEnabled(true)
            await #expect(throws: FeatureRPC.Failure.unavailable) {
                try await supervisor.route(ping, timeout: .seconds(2))
            }
            #expect(state.launchCount == 1)

            state.setScreenshotEnabled(false)
            await #expect(throws: FeatureRPC.Failure.unavailable) { try await supervisor.route(ping) }
            #expect(state.launchCount == 1)

            state.setScreenshotEnabled(true)
            await #expect(throws: FeatureRPC.Failure.unavailable) {
                try await supervisor.route(ping, timeout: .seconds(2))
            }
            #expect(state.launchCount == 2)
        }
        #expect(await supervisor.shutdown())
    }
}

private final class RouteAvailability: @unchecked Sendable {
    private let lock = NSLock()
    private var current = FeatureAvailability(disabledFeatures: [.screenshot])
    private var launches = 0

    var availability: FeatureAvailability { lock.withLock { current } }
    var launchCount: Int { lock.withLock { launches } }

    func setScreenshotEnabled(_ enabled: Bool) {
        lock.withLock { current.setEnabled(enabled, for: .screenshot) }
    }

    func recordLaunch() {
        lock.withLock { launches += 1 }
    }
}
