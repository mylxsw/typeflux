import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// The tools route (`.launcherOnly`): search, ring and tools without AI, voice or sign-in.
@Suite(.serialized, .exclusiveUIState)
@MainActor
struct OnboardingToolsRouteTests {
    private typealias UI = SettingsBehaviorTestSupport

    @MainActor
    private final class PermissionStub {
        var statuses: [SettingsPermission: SettingsPermissionStatus] = [:]
        var requests: [SettingsPermission] = []

        func model(_ session: OnboardingViewModel) -> OnboardingPermissionsModel {
            let service = SettingsPermissionService(status: { self.statuses[$0] ?? .notGranted },
                                                    request: { self.requests.append($0) })
            return OnboardingPermissionsModel(session: session, service: service, opensSettings: { _ in false })
        }
    }

    private func session(_ settings: SettingsStore, analytics: AnalyticsEventReporting? = nil) -> OnboardingViewModel {
        let library = AskModelLibrary(defaults: settings.defaults, automaticallyLoadsCatalog: false)
        return OnboardingViewModel(settingsStore: settings, modelLibrary: library,
                                   globeKeyReader: OnboardingReadyGlobeKey(),
                                   localModelManager: OnboardingTestModelManager(),
                                   analyticsReporter: analytics ?? NoopAnalyticsEventReporter.shared,
                                   onComplete: {})
    }

    // MARK: - Navigation and deferred state

    @Test func `the tools route shows feature selection before permissions and keeps saved models`() async throws {
        try await UI.withFixture { settings in
            settings.sttProvider = .whisperAPI
            let recorder = AnalyticsEventRecorder()
            let model = session(settings, analytics: recorder)
            model.currentStep = .route
            model.chooseRoute(.launcherOnly)
            #expect(model.currentStep == .route, "selection alone never navigates")
            model.advance()
            #expect(model.currentStep == .features)
            model.advance()
            #expect(model.currentStep == .permissions)
            #expect(model.skipConfirmation == nil)
            #expect(model.serviceRoute == .launcherOnly && model.speechSkipped && model.aiSkipped)
            #expect(settings.onboardingSpeechDeferred && settings.onboardingAIDeferred)
            #expect(settings.sttProvider == .whisperAPI, "deferring must not clear an existing provider")
            #expect(recorder.events.last?.name == "onboarding_step_completed")
            let properties = ["step": "features", "skipped": "false", "route": "launcherOnly"]
            #expect(recorder.events.last?.properties == properties)
            let steps: [OnboardingStep] = [
                .welcome, .route, .features, .permissions, .fileSearch, .shortcuts, .try, .recall
            ]
            #expect(model.visibleSteps == steps)
            model.goBack()
            #expect(model.currentStep == .features)
            model.goBack()
            #expect(model.currentStep == .route)
            model.chooseRoute(.cloud)
            #expect(!model.speechSkipped && !model.aiSkipped)
            #expect(model.visibleSteps.contains(.cloud))
        }
    }

    @Test func `completion reports the route and deferred setup resumes from settings`() async throws {
        try await UI.withFixture { settings in
            let recorder = AnalyticsEventRecorder()
            let model = session(settings, analytics: recorder)
            model.currentStep = .route
            model.chooseRoute(.launcherOnly)
            model.advance()
            model.currentStep = .recall
            model.advance()
            let completed = try #require(recorder.events.first { $0.name == "onboarding_completed" })
            #expect(completed.properties["route"] == "launcherOnly")
            #expect(settings.isOnboardingCompleted)
            #expect(settings.onboardingSpeechDeferred && settings.onboardingAIDeferred)

            let later = session(settings)
            later.resumeDeferredSetup()
            #expect(later.serviceRoute == .custom && later.currentStep == .speech)
            #expect(later.speechSkipped && later.aiSkipped)
        }
    }

    @Test func `the skip dialog path still lands on the same deferred state`() async throws {
        try await UI.withFixture { settings in
            let model = session(settings)
            model.chooseRoute(.cloud)
            model.currentStep = .cloud
            model.skipConfirmation = .allModels
            model.confirmSkip()
            #expect(model.currentStep == .permissions && model.serviceRoute == .launcherOnly)
            #expect(model.skipConfirmation == nil && model.stepDirection == 1)
        }
    }

    // MARK: - Permissions

    @Test func `permissions need only accessibility and lead optional access with screen recording`() async throws {
        try await UI.withFixture { settings in
            let model = session(settings)
            let stub = PermissionStub()
            let permissions = stub.model(model)
            model.permissionsModel = permissions
            model.chooseRoute(.cloud)
            let cloudOptional = permissions.optional
            #expect(cloudOptional == [.screenRecording])
            #expect(permissions.copyKey("subtitle") == "subtitle")
            #expect(permissions.copyKey("accessibility.summary") == "accessibility.summary")
            permissions.applyRouteDefaults()
            #expect(!permissions.optionalExpanded)

            model.currentStep = .route
            model.chooseRoute(.launcherOnly)
            model.advance()
            model.advance()
            #expect(permissions.required == [.accessibility])
            #expect(permissions.optional.first == .screenRecording)
            #expect(permissions.optional == [.screenRecording, .microphone])
            #expect(!permissions.optional.contains(.speechRecognition))
            #expect(permissions.copyKey("subtitle") == "subtitle.launcherOnly")
            #expect(permissions.copyKey("screenRecording.summary") == "screenRecording.summary.launcherOnly")
            #expect(permissions.copyKey("calendar.summary") == "calendar.summary")
            permissions.applyRouteDefaults()
            #expect(permissions.optionalExpanded)

            await permissions.refresh()
            #expect(permissions.canContinue == false && permissions.nextPending == .accessibility)
            stub.statuses[.accessibility] = .granted
            await permissions.refresh()
            #expect(permissions.canContinue == true && permissions.footerHint == nil)
            #expect(model.canAdvance)
            #expect(stub.requests.isEmpty, "the tools route never prompts for microphone or speech")
        }
    }

    // MARK: - Practice

    @Test func `practice opens on the launcher and groups features that need AI`() async throws {
        try await UI.withFixture { settings in
            let model = session(settings)
            let practice = model.tryModel
            model.chooseRoute(.cloud)
            #expect(practice.defaultFeature == .voice)
            #expect(practice.unavailableFeatures.isEmpty)

            model.chooseRoute(.launcherOnly)
            model.speechSkipped = true; model.aiSkipped = true
            #expect(practice.defaultFeature == .launcher)
            practice.selectFeature(.voice)
            practice.prepareForEntry()
            #expect(practice.selectedFeature == .launcher)
            #expect(practice.availableFeatures == [.launcher, .ring])
            #expect(practice.unavailableFeatures == [.voice, .chat])
            practice.markTried(.voice)
            practice.markTried(.chat)
            #expect(!practice.isTried(.voice) && !practice.isTried(.chat))
            practice.markTried(.launcher)
            practice.markTried(.ring)
            #expect(practice.isTried(.launcher) && practice.isTried(.ring))

            practice.session = nil
            #expect(practice.defaultFeature == .launcher, "fall back to a feature that never needs AI")
        }
    }

    // MARK: - Shortcuts

    @Test func `voice shortcuts fold away on the tools route and keep their conflicts out of the hint`() async throws {
        try await UI.withFixture { settings in
            let model = session(settings)
            let shortcuts = OnboardingShortcutsModel(session: model, systemReader: { .none })
            #expect(OnboardingShortcutsModel.voiceTargets + OnboardingShortcutsModel.toolTargets
                == OnboardingShortcutsModel.targets)
            #expect(shortcuts.visibleTargets == OnboardingShortcutsModel.targets)

            model.chooseRoute(.launcherOnly)
            #expect(shortcuts.visibleTargets == OnboardingShortcutsModel.toolTargets)
            // Give the folded voice shortcut a clash with a tool so only the visible side counts.
            settings.personaHotkey = settings.askHotkey
            let foldedCount = shortcuts.conflictCount
            shortcuts.voiceExpanded = true
            #expect(shortcuts.visibleTargets == OnboardingShortcutsModel.targets)
            #expect(foldedCount == OnboardingShortcutsModel.toolTargets.filter { shortcuts.conflict($0) != nil }.count)
            #expect(shortcuts.conflictCount > foldedCount)
            #expect(shortcuts.conflict(.builtIn(.persona)) != nil)
        }
    }

    // MARK: - Copy

    @Test func `new tools route copy exists in all five languages`() {
        let keys: [(String, [String])] = [
            ("OnboardingRoute", ["toolsTitle", "toolsDetail", "noSignIn", "title", "subtitle", "eyebrow"]),
            ("OnboardingPermissions", ["subtitle.launcherOnly", "accessibility.summary.launcherOnly",
                                       "screenRecording.summary.launcherOnly", "voiceDeferred"]),
            ("OnboardingTry", ["group.needsAI", "unlockAI", "launcher.alternatives"]),
            ("OnboardingShortcuts", ["voiceDeferred", "expand", "collapse"])
        ]
        for language in AppLanguage.allCases {
            for (table, names) in keys {
                for key in names {
                    let value = OnboardingStrings.text(key, table: table, language: language)
                    #expect(value != key && !value.isEmpty, "\(language.rawValue) \(table).\(key)")
                }
            }
            #expect(OnboardingStrings.text("skipAll", language: language) == "skipAll",
                    "the old route-page skip link copy is gone")
        }
        #expect(OnboardingStrings.text("title", table: "OnboardingRoute", language: .simplifiedChinese) == "选择开始方式")
    }

}
