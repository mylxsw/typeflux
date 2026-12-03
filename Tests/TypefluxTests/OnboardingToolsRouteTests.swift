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

    @Test func `choosing the tools route goes straight to permissions and keeps saved models`() async throws {
        try await UI.withFixture { settings in
            settings.sttProvider = .whisperAPI
            let recorder = AnalyticsEventRecorder()
            let model = session(settings, analytics: recorder)
            model.currentStep = .route
            model.chooseRoute(.launcherOnly)
            #expect(model.currentStep == .route, "selection alone never navigates")
            model.advance()
            #expect(model.currentStep == .permissions)
            #expect(model.skipConfirmation == nil)
            #expect(model.serviceRoute == .launcherOnly && model.speechSkipped && model.aiSkipped)
            #expect(settings.onboardingSpeechDeferred && settings.onboardingAIDeferred)
            #expect(settings.sttProvider == .whisperAPI, "deferring must not clear an existing provider")
            #expect(recorder.events.last?.name == "onboarding_step_completed")
            #expect(recorder.events.last?.properties == ["step": "route", "skipped": "true", "route": "launcherOnly"])
            #expect(model.visibleSteps == [.welcome, .route, .permissions, .fileSearch, .shortcuts, .try, .recall])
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
            #expect(cloudOptional == SettingsPermission.allCases.filter { !$0.isRequired })
            #expect(permissions.copyKey("subtitle") == "subtitle")
            #expect(permissions.copyKey("accessibility.summary") == "accessibility.summary")
            permissions.applyRouteDefaults()
            #expect(!permissions.optionalExpanded)

            model.currentStep = .route
            model.chooseRoute(.launcherOnly)
            model.advance()
            #expect(permissions.required == [.accessibility])
            #expect(permissions.optional.first == .screenRecording)
            #expect(Set(permissions.optional) == Set(cloudOptional))
            #expect(!permissions.optional.contains(.microphone) && !permissions.optional.contains(.speechRecognition))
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

    // MARK: - Rendered flow, screenshots and timings

    // swiftlint:disable:next function_body_length
    @Test func `rendered tools route runs end to end with screenshots and timings`() async throws {
        for language in [AppLanguage.simplifiedChinese, .english] {
            for appearance in [AppearanceMode.light, .dark] {
                try await UI.withFixture { settings in
                    settings.appLanguage = language
                    AppLocalization.shared.setLanguage(language)
                    let model = session(settings)
                    let stub = PermissionStub()
                    model.permissionsModel = stub.model(model)
                    let tag = "\(language.rawValue)-\(appearance.rawValue)"
                    try await UI.withWindow(OnboardingView(viewModel: model, appearanceMode: appearance),
                                            width: 960, height: 664, nativeWindow: true) { window, host in
                        window.appearance = AppAppearance.nsAppearance(for: appearance)
                        func route(_ key: String) -> String {
                            OnboardingStrings.text(key, table: "OnboardingRoute")
                        }

                        // Route page: two model cards plus the tools row; nothing is lost below the fold.
                        model.currentStep = .route
                        let routeShown = try await measure { UI.contains(route("toolsTitle"), in: host) }
                        #expect(!UI.contains("skipAll", in: host))
                        try await snapshot(host, "01-route-default-\(tag)")
                        try UI.button(route("toolsTitle"), in: host).press()
                        #expect(model.serviceRoute == .launcherOnly && model.currentStep == .route)
                        try await snapshot(host, "02-route-tools-selected-\(tag)")

                        // Continue: no dialog, permissions with only Accessibility required.
                        let permissionsText = OnboardingStrings.text("subtitle.launcherOnly",
                                                                     table: "OnboardingPermissions")
                        try UI.button(OnboardingStrings.text("continue"), in: host).press()
                        let toPermissions = try await measure { UI.contains(permissionsText, in: host) }
                        #expect(model.currentStep == .permissions && model.skipConfirmation == nil)
                        #expect(UI.contains(OnboardingStrings.text("voiceDeferred", table: "OnboardingPermissions"),
                                            in: host))
                        #expect(!UI.contains(OnboardingStrings.text("microphone.title", table: "OnboardingPermissions"),
                                             in: host))
                        try await UI.wait { model.permissionsModel.optionalExpanded }
                        try await snapshot(host, "03-permissions-\(tag)")
                        stub.statuses[.accessibility] = .granted
                        await model.permissionsModel.refresh()
                        try await UI.wait("Continue to enable once Accessibility is granted") {
                            model.canAdvance && UI.elements(in: host).contains {
                                $0.label == OnboardingStrings.text("continue")
                                    && $0.value("isAccessibilityEnabled") as? Bool == true
                            }
                        }
                        try UI.button(OnboardingStrings.text("continue"), in: host).press()
                        #expect(model.currentStep == .fileSearch)

                        // Shortcuts: tools first, voice folded until asked for.
                        model.currentStep = .shortcuts
                        let shortcutsShown = try await measure {
                            UI.contains(OnboardingShortcutsModel.text("voiceDeferred"), in: host)
                        }
                        #expect(!UI.contains(OnboardingShortcutsModel.text("activation"), in: host))
                        try await snapshot(host, "04-shortcuts-\(tag)")
                        try UI.button(OnboardingShortcutsModel.text("voice"), in: host).press()
                        try await UI.wait { UI.contains(OnboardingShortcutsModel.text("activation"), in: host) }
                        model.shortcutsModel.voiceExpanded = false

                        // Practice: the launcher is ready, voice and chat wait for AI.
                        model.currentStep = .try
                        let tryShown = try await measure {
                            UI.contains(OnboardingStrings.text("group.needsAI", table: "OnboardingTry"), in: host)
                        }
                        #expect(model.tryModel.selectedFeature == .launcher)
                        #expect(UI.contains(OnboardingStrings.text("launcher.query", table: "OnboardingTry"), in: host))
                        try await snapshot(host, "05-try-\(tag)")
                        try UI.button(OnboardingStrings.text("unlockAI", table: "OnboardingTry"), in: host).press()
                        #expect(model.currentStep == .route, "voice and AI can still be set up from practice")

                        print("GUL740_METRIC \(tag) route_render_ms=\(routeShown) route_to_permissions_ms=\(toPermissions)"
                            + " shortcuts_render_ms=\(shortcutsShown) try_render_ms=\(tryShown)")
                        for value in [routeShown, toPermissions, shortcutsShown, tryShown] {
                            #expect(value < 1000, "page transitions stay well under a second")
                        }
                    }
                }
            }
        }
    }

    /// Milliseconds until `condition` holds on the rendered page.
    private func measure(_ condition: () -> Bool) async throws -> Int {
        let start = ContinuousClock.now
        try await UI.wait("the page to render", condition)
        let elapsed: Duration = ContinuousClock.now - start
        let parts = elapsed.components
        return Int(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15)
    }

    private func snapshot(_ host: NSView, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(250))
        try UI.snapshot(host, name: "gul740-" + name)
    }
}
