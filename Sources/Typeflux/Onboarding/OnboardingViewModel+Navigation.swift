import SwiftUI

extension OnboardingViewModel {
    var visibleSteps: [Step] {
        Step.visibleSteps(for: serviceRoute, features: selectedFeatures)
    }

    var canGoBack: Bool {
        visibleSteps.firstIndex(of: currentStep).map { $0 > 0 } ?? false
    }

    var isLastStep: Bool {
        currentStep == .recall
    }

    var canAdvance: Bool {
        guard !isPageBusy else { return false }
        if let ready = pageReadiness {
            return ready
        }
        switch currentStep {
        case .speech, .llm: return false
        case .permissions: return allRequiredPermissionsGranted
        default: return true
        }
    }

    func chooseRoute(_ route: ServiceRoute) {
        serviceRoute = route
        speechSkipped = false
        aiSkipped = false
        if !visibleSteps.contains(currentStep) {
            currentStep = .route
        }
    }

    func returnToRoute() {
        skipConfirmation = nil
        stepDirection = -1
        currentStep = .route
    }

    func useCustomModels() {
        chooseRoute(.custom)
        stepDirection = 1
        currentStep = visibleSteps.drop(while: { $0 != .features }).dropFirst().first ?? .recall
    }

    func resumeDeferredSetup() {
        serviceRoute = .custom
        speechSkipped = settingsStore.onboardingSpeechDeferred
        aiSkipped = settingsStore.onboardingAIDeferred
        let deferred = [speechSkipped ? Step.speech : nil, aiSkipped ? .llm : nil, .permissions]
            .compactMap { $0 }.first(where: visibleSteps.contains)
        currentStep = deferred ?? .features
    }

    func advance() {
        guard canAdvance else { return }
        if currentStep == .fileSearch {
            guard skipConfirmation == nil else { return }
            guard fileSearchChoice != .off else {
                skipConfirmation = .fileSearch
                return
            }
            applyFileSearchChoice()
        }
        if currentStep == .features {
            settingsStore.setFeaturesEnabled(Dictionary(uniqueKeysWithValues: AppFeature.topLevel.map {
                ($0, selectedFeatures.contains($0))
            }))
            if serviceRoute == .launcherOnly {
                reportCurrentStepCompleted(skipped: false)
                enterLauncherOnly()
                return
            }
        }
        if currentStep == .cloud, cloudModel.canContinue == true {
            // Recheck before committing the setup the footer offered. An account
            // refresh may have started before the new footer state was rendered.
            cloudModel.updateReadiness()
            guard cloudModel.canContinue == true else { return }
        }
        let cloudSetupDeferred = currentStep == .cloud && (cloudModel.isBusy || cloudModel.canContinue != true)
        reportCurrentStepCompleted(skipped: cloudSetupDeferred)
        if currentStep == .cloud, !cloudSetupDeferred {
            applyCloudSelection()
        }
        if currentStep == .speech {
            speechSkipped = false; settingsStore.onboardingSpeechDeferred = false
        }
        if currentStep == .llm {
            modelLibrary.defaultReference = modelLibrary.rewriteReference
            aiSkipped = false
            settingsStore.onboardingAIDeferred = false
        }
        if currentStep == .permissions {
            settingsStore.onboardingPermissionsDeferred = false
        }
        advanceToNextStepOrComplete()
    }

    func goBack() {
        guard let previous = adjacentStep(offset: -1) else { return }
        stepDirection = -1
        currentStep = previous
    }

    func skipPermissions() {
        guard currentStep == .permissions else { return }
        skipConfirmation = .permissions
    }

    func confirmSkip(_ confirmedTarget: SkipTarget? = nil) {
        guard let target = confirmedTarget ?? skipConfirmation else { return }
        guard target != .fileSearch || currentStep == .fileSearch else { return }
        skipConfirmation = nil
        if target == .allModels {
            serviceRoute = .launcherOnly // Report the route the user is about to take.
        }
        reportCurrentStepCompleted(skipped: true)
        switch target {
        case .allModels:
            enterLauncherOnly()
        case .speech:
            speechSkipped = true
            settingsStore.onboardingSpeechDeferred = true
            advanceToNextStepOrComplete()
        case .language:
            aiSkipped = true
            settingsStore.onboardingAIDeferred = true
            advanceToNextStepOrComplete()
        case .permissions:
            settingsStore.onboardingPermissionsDeferred = true
            advanceToNextStepOrComplete()
        case .fileSearch:
            fileSearchChoice = .off
            applyFileSearchChoice()
            advanceToNextStepOrComplete()
        }
    }

    /// Defers voice and AI setup and continues with the selected features.
    func enterLauncherOnly() {
        skipConfirmation = nil
        serviceRoute = .launcherOnly
        speechSkipped = true; aiSkipped = true
        settingsStore.onboardingSpeechDeferred = selectedFeatures.contains(.voice)
        settingsStore.onboardingAIDeferred = Step.configuresLanguage(for: selectedFeatures)
        stepDirection = 1
        currentStep = visibleSteps.drop(while: { $0 != .features }).dropFirst().first ?? .recall
    }

    func advanceToNextStepOrComplete() {
        if isLastStep {
            complete(); return
        }
        guard let next = adjacentStep(offset: 1) else { return }
        stepDirection = 1
        currentStep = next
    }

    private func adjacentStep(offset: Int) -> Step? {
        let steps = visibleSteps
        guard let index = steps.firstIndex(of: currentStep), steps.indices.contains(index + offset) else { return nil }
        return steps[index + offset]
    }
}
