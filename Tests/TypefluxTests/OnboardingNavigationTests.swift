import Combine
import Foundation
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct OnboardingNavigationTests {
    @Test func `feature selections set the actual steps and number them without gaps`() {
        let all = Set(AppFeature.topLevel)
        struct Path {
            let route: OnboardingViewModel.ServiceRoute
            let features: Set<AppFeature>
            let middle: [OnboardingStep]

            init(_ route: OnboardingViewModel.ServiceRoute, _ features: Set<AppFeature>, _ middle: [OnboardingStep]) {
                self.route = route
                self.features = features
                self.middle = middle
            }
        }
        let cases: [Path] = [
            .init(.cloud, all, [.cloud, .permissions, .fileSearch, .shortcuts, .try]),
            .init(.custom, all, [.speech, .llm, .permissions, .fileSearch, .shortcuts, .try]),
            .init(.launcherOnly, all, [.permissions, .fileSearch, .shortcuts, .try]),
            .init(.custom, [.voice], [.speech, .llm, .permissions, .shortcuts, .try]),
            .init(.cloud, [.launcher], [.permissions, .fileSearch, .shortcuts, .try]),
            .init(.cloud, [.notes], [.shortcuts]),
            .init(.cloud, [], [])
        ]
        for path in cases {
            let steps = OnboardingStep.visibleSteps(for: path.route, features: path.features)
            #expect(steps == [.welcome, .route, .features] + path.middle + [.recall])
            #expect(steps[0].pill(in: steps) == nil)
            for (index, step) in steps.enumerated().dropFirst() {
                #expect(step.pill(in: steps) == String(format: "%02d / %02d", index, steps.count - 1))
                #expect(step.analyticsName == step.rawValue)
            }
        }
    }

    @Test func `narrow selections limit privileges and shortcut targets`() {
        #expect(OnboardingStep.permissions(for: []).isEmpty)
        #expect(OnboardingStep.permissions(for: [.voice]) == [.microphone, .accessibility])
        #expect(OnboardingStep.permissions(for: [.launcher]) == [.accessibility, .fullDiskAccess])
        #expect(OnboardingStep.shortcutTargets(for: [.voice]) == OnboardingShortcutsModel.voiceTargets)
        #expect(OnboardingStep.shortcutTargets(for: [.launcher]) == [.builtIn(.ask)])
        let captureTargets = OnboardingStep.shortcutTargets(for: [.screenshot, .translation])
        #expect(captureTargets.contains(.action(.screenshotTranslation)))
        #expect(!OnboardingStep.shortcutTargets(for: [.screenshot]).contains(.action(.screenshotTranslation)))
    }

    @Test func `recovery prioritizes speech then AI then permissions without erasing settings`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { settings in
            let model = OnboardingViewModel(settingsStore: settings, onComplete: {})
            settings.activationHotkey = .rightCommandActivation
            for (speech, ai, expected) in [(true, true, OnboardingStep.speech), (false, true, .llm),
                                           (false, false, .permissions)] {
                settings.onboardingSpeechDeferred = speech
                settings.onboardingAIDeferred = ai
                model.resumeDeferredSetup()
                #expect(model.currentStep == expected)
                #expect(model.serviceRoute == .custom)
                #expect(model.speechSkipped == speech && model.aiSkipped == ai)
                #expect(settings.activationHotkey == .rightCommandActivation)
            }
        }
    }

    @Test func `route changes and invalid destinations never accidentally complete`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { settings in
            let model = OnboardingViewModel(settingsStore: settings, onComplete: {})
            model.goBack()
            #expect(model.currentStep == .welcome)
            #expect(!model.canGoBack)
            model.currentStep = .speech // Invalid on the Cloud route.
            model.advanceToNextStepOrComplete()
            #expect(!settings.isOnboardingCompleted)
            model.chooseRoute(.cloud)
            #expect(model.currentStep == .route)
            model.currentStep = .cloud
            model.useCustomModels()
            #expect(model.currentStep == .speech && model.serviceRoute == .custom)
            model.skipConfirmation = .speech
            model.returnToRoute()
            #expect(model.currentStep == .route && model.skipConfirmation == nil)
            model.chooseRoute(.launcherOnly)
            model.advance()
            #expect(model.currentStep == .features)
            model.advance()
            #expect(model.skipConfirmation == nil)
            #expect(model.currentStep == .permissions)
            #expect(model.speechSkipped && model.aiSkipped)
            model.goBack()
            #expect(model.currentStep == .features)
            model.currentStep = .shortcuts
            model.advance()
            #expect(model.currentStep == .try)
            model.goBack()
            #expect(model.currentStep == .shortcuts)
        }
    }

    @Test func `page adapters forward readiness busy and inline actions to the shell`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { settings in
            let model = OnboardingViewModel(settingsStore: settings, onComplete: {})
            var changes = 0
            let subscription = model.objectWillChange.sink { changes += 1 }
            defer { subscription.cancel() }
            var calls = 0
            let action = { calls += 1 }
            model.routeModel.canContinue = false; model.routeModel.primaryAction = action
            model.speechModel.canContinue = false; model.speechModel.primaryAction = action
            model.llmModel.canContinue = false; model.llmModel.primaryAction = action
            model.permissionsModel.canContinue = false; model.permissionsModel.primaryAction = action
            model.shortcutsModel.canContinue = false; model.shortcutsModel.primaryAction = action
            model.tryModel.canContinue = false; model.tryModel.primaryAction = action
            let unadaptedPages: Set<OnboardingStep> = [.welcome, .features, .recall, .cloud, .fileSearch]
            for step in OnboardingStep.allCases where !unadaptedPages.contains(step) {
                model.currentStep = step
                #expect(!model.canAdvance)
                #expect(!model.isPageBusy)
                model.performSetupAction()
            }
            #expect(calls == 6)
            model.currentStep = .cloud
            model.cloudModel.isBusy = true
            #expect(!model.isSetupActionRunning && model.canAdvance)
            model.performSetupAction()
            #expect(model.currentStep == .permissions && calls == 6)
            let count = changes
            model.tryModel.canContinue = true
            await Task.yield()
            try await SettingsBehaviorTestSupport.wait { changes > count }
            model.currentStep = .welcome
            #expect(model.pageReadiness == nil && model.pagePrimaryAction == nil && !model.isPageBusy)
        }
    }

    @Test func `missing page readiness never falls back to the removed editor flow`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { settings in
            let model = OnboardingViewModel(settingsStore: settings, onComplete: {})
            model.speechModel.canContinue = nil
            model.llmModel.canContinue = nil
            for step in [OnboardingStep.speech, .llm] {
                model.currentStep = step
                #expect(!model.canAdvance)
                model.performSetupAction()
                #expect(model.currentStep == step)
            }
        }
    }

    @Test func `page tables resolve in all five languages and preserve format arguments`() {
        for language in AppLanguage.allCases {
            for step in OnboardingStep.allCases where step != .welcome && step != .features {
                #expect(OnboardingStrings.text("title", table: step.table, language: language) != "title")
                #expect(OnboardingStrings.text("eyebrow", table: step.table, language: language) != "eyebrow")
                if step != .try {
                    #expect(OnboardingStrings.text("subtitle", table: step.table, language: language) != "subtitle")
                }
            }
            for key in ["back", "start", "finish", "continue", "later", "skip", "custom"] {
                #expect(OnboardingStrings.text(key, language: language) != key)
            }
        }
        #expect(OnboardingStrings.text("missing", table: "UnknownTable") == "missing")
        #expect(OnboardingStrings.text("%d", arguments: [42]) == "42")
    }
}
