import Combine
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct OnboardingNavigationTests {
    @Test func `all routes keep six progress stages and always reach recall`() {
        let cases: [(OnboardingViewModel.ServiceRoute, [OnboardingStep])] = [
            (.cloud, [.welcome, .route, .cloud, .permissions, .fileSearch, .shortcuts, .try, .recall]),
            (.custom, [.welcome, .route, .speech, .llm, .permissions, .fileSearch, .shortcuts, .try, .recall]),
            (.launcherOnly, [.welcome, .route, .permissions, .fileSearch, .shortcuts, .try, .recall])
        ]
        for (route, expected) in cases {
            #expect(OnboardingStep.visibleSteps(for: route) == expected)
        }
        for step in OnboardingStep.allCases {
            #expect(step.analyticsName == step.rawValue)
            #expect(step.isCentered == [.route, .cloud].contains(step))
        }
        #expect(OnboardingStep.allCases.map(\.pill) == [
            nil, "01 / 06", "01 / 06", "01 / 06", "01 / 06", "02 / 06", "03 / 06", "04 / 06", "05 / 06", "06 / 06"
        ])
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
            // Picking the tools route is the confirmation: no skip dialog, straight to permissions.
            #expect(model.skipConfirmation == nil)
            #expect(model.currentStep == .permissions)
            #expect(model.speechSkipped && model.aiSkipped)
            model.goBack()
            #expect(model.currentStep == .route)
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
            for step in OnboardingStep.allCases where ![.welcome, .recall, .cloud, .fileSearch].contains(step) {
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
            for step in OnboardingStep.allCases where step != .welcome {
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
