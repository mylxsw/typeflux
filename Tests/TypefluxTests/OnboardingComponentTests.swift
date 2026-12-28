import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct OnboardingComponentTests {
    @Test func resumingSetupSelectsTheFirstDeferredStepAndKeepsShortcuts() async throws {
        try await SettingsBehaviorTestSupport.withFixture { settings in
            let library = AskModelLibrary(defaults: settings.defaults, automaticallyLoadsCatalog: false)
            let model = OnboardingViewModel(settingsStore: settings, modelLibrary: library,
                                            globeKeyReader: OnboardingReadyGlobeKey(),
                                            localModelManager: OnboardingTestModelManager(), onComplete: {})
            for (speech, ai, step) in [(true, true, OnboardingStep.speech),
                                       (false, true, .llm), (false, false, .permissions)] {
                settings.onboardingSpeechDeferred = speech
                settings.onboardingAIDeferred = ai
                settings.activationHotkey = .rightCommandActivation
                model.resumeDeferredSetup()
                #expect(model.currentStep == step)
                #expect(model.serviceRoute == .custom)
                #expect(settings.activationHotkey == .rightCommandActivation)
            }
        }
    }
}
