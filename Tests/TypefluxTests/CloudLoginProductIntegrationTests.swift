import AppKit
@testable import Typeflux
import XCTest

extension CloudLoginSyncCoordinatorTests {

    func testSwitchingSpeechPreservesAnExistingCloudRewriteModel() async throws {
        let settings = makeSettingsStore()
        settings.sttProvider = .aliCloud
        let rewriteModel = AskCloudModel(id: "chosen-rewrite", name: "Chosen Rewrite", scenarios: ["rewrite"])
        settings.defaults.set(try JSONEncoder().encode([rewriteModel]), forKey: AskModelLibrary.rewriteCatalogKey)
        settings.defaults.set(rewriteModel.reference, forKey: "llm.profile.reference")
        let state = makeAuthState(subscription: activeSubscription())
        let prompt = RecordingCloudModelDefaultsPrompt(shouldConfirm: true)
        let coordinator = CloudLoginSyncCoordinator(settingsStore: settings, authState: state, promptPresenter: prompt,
                                                    languageProvider: { $0.effectiveLLMProvider })

        await signIn(state)
        try await waitForPromptCount(1, in: prompt)

        XCTAssertEqual(settings.sttProvider, .typefluxOfficial)
        XCTAssertEqual(settings.rewriteModelReference, rewriteModel.reference)
        XCTAssertEqual(settings.textLLMConfiguration().provider, .typefluxCloud)
        withExtendedLifetime(coordinator) {}
    }
}
