import Foundation
import Testing
@testable import Typeflux

@MainActor
@Suite(.exclusiveUIState)
struct AskTranslationAccessTests {
    @Test func `missing key stops both streaming and dictionary before transport`() async throws {
        let fixture = TranslationPanelFixture()
        defer { fixture.clean() }
        let llm = OpenAICompatibleLLMService(settingsStore: fixture.settings, configuration: {
            .init(provider: .openAI, baseURL: "https://example.invalid", model: "test", apiKey: " ")
        })
        let engine = AskAITranslationEngine(service: llm) { "test" }
        await #expect(throws: AskTranslationAccess.missingKey) {
            for try await _ in engine.streamTranslation("An example.", from: "en", to: "fr") {}
        }
        await #expect(throws: AskTranslationAccess.missingKey) {
            try await engine.lookUp("example", from: "en", to: "fr", generation: "1")
        }
        for provider in [LLMRemoteProvider.custom, .freeModel, .typefluxCloud] {
            try AskTranslationAccess.validate(.init(
                provider: provider,
                baseURL: "http://localhost",
                model: "m",
                apiKey: ""
            ))
        }
        #expect(throws: AskTranslationAccess.missingModel) {
            try AskTranslationAccess.validate(.init(provider: .custom, baseURL: "", model: "", apiKey: ""))
        }
        #expect(fixture.settings.translationLLMConfiguration(reference: "cloud:default").provider == .typefluxCloud)
    }

    @Test func `recovery uses service and status without echoing response`() {
        let cases: [(Error, AskTranslationFailure.Recovery)] = [
            (AskTranslationAccess.missingKey, .setup), (AskTranslationAccess.missingModel, .setup),
            (TypefluxCloudLLMError.notLoggedIn, .signIn),
            (NSError(domain: "SSE", code: 401, userInfo: [NSLocalizedDescriptionKey: "private"]), .configure),
            (NSError(domain: "LLM", code: 403), .configure),
            (NSError(domain: "SSE", code: 429), .retry),
            (NSError(domain: "SSE", code: 503), .retry),
            (URLError(.notConnectedToInternet), .retry),
            (AskTranslationServiceError.quota, .configure),
            (TypefluxCloudBillingError(reason: .subscriptionRequired, serverMessage: "private"),
             .credits(purchasable: nil, remaining: nil, plans: true)),
            (CloudCreditsExhaustedError(details: .init(monthlyRemaining: 8, purchasable: true)),
             .credits(purchasable: true, remaining: 8, plans: false)),
            (CloudCreditsExhaustedError(details: .init(periodEnd: "2027-01-01T00:00:00Z")),
             .credits(purchasable: false, remaining: 0, plans: false))
        ]
        for (error, recovery) in cases {
            let failure = AskTranslationFailure.presenting(
                error,
                service: .ai(),
                source: "en",
                target: "fr",
                interface: .english
            )
            #expect(failure.recovery == recovery)
            #expect(!failure.message.contains("private"))
        }
        let unknown = AskTranslationFailure.presenting(AskPluginFailure(message: ""), service: .device,
                                                       source: nil, target: "fr", interface: .english)
        #expect(unknown.recovery == .none)
    }

    @Test func `return copies first success and cloud retry is scoped`() async {
        let fixture = TranslationPanelFixture()
        defer { fixture.clean() }
        let model = fixture.model
        model.open(source: .input)
        model.text = "The meeting starts at nine."
        model.submit()
        await model.waitForTranslation()
        model.pinned = true
        model.output?.translation?.results[0].state = .failed(.init(message: "", recovery: .none))
        model.submit()
        #expect(fixture.copied == ["AI answer"])
        model.perform(.init(
            kind: .rerun(["useCloud": "ai.primary", "retryService": "ai.primary"]),
            title: "",
            symbol: ""
        ))
        await model.waitForTranslation()
        #expect(fixture.device.requests.count == 1)
        #expect(fixture.ai.requests.count == 2)
        #expect(model.stack.results.last?.service.modelReference == "cloud:default")
        #expect(fixture.settings.askTranslationSettings.modelReference == "")
    }
}
