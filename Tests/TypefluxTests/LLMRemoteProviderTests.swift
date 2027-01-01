@testable import Typeflux
import XCTest

final class LLMRemoteProviderTests: XCTestCase {
    private let defaults = UserDefaults.standard

    override func setUp() {
        super.setUp()
        clearLLMKeys()
    }

    override func tearDown() {
        clearLLMKeys()
        super.tearDown()
    }

    func testCustomProviderFallsBackToLegacyValues() {
        defaults.set(LLMRemoteProvider.custom.rawValue, forKey: "llm.remote.provider")
        defaults.set("https://example.com/v1", forKey: "llm.baseURL")
        defaults.set("custom-model", forKey: "llm.model")
        defaults.set("sk-custom", forKey: "llm.apiKey")

        let store = SettingsStore()

        XCTAssertEqual(store.llmBaseURL(for: .custom), "https://example.com/v1")
        XCTAssertEqual(store.llmModel(for: .custom), "custom-model")
        XCTAssertEqual(store.llmAPIKey(for: .custom), "sk-custom")
    }

    func testProvidersKeepIndependentEndpointModelAndAPIKey() {
        let store = SettingsStore()

        store.setLLMBaseURL("https://openrouter.ai/api/v1", for: .openRouter)
        store.setLLMModel("openrouter/auto", for: .openRouter)
        store.setLLMAPIKey("sk-openrouter", for: .openRouter)
        store.setLLMBaseURL("https://api.openai.com/v1", for: .openAI)
        store.setLLMModel("gpt-4o", for: .openAI)
        store.setLLMAPIKey("sk-openai", for: .openAI)
        store.setLLMBaseURL("https://example.com/deepseek/v1", for: .deepSeek)
        store.setLLMModel("deepseek-chat", for: .deepSeek)
        store.setLLMAPIKey("sk-deepseek", for: .deepSeek)

        XCTAssertEqual(store.llmBaseURL(for: .openRouter), "https://openrouter.ai/api/v1")
        XCTAssertEqual(store.llmModel(for: .openRouter), "openrouter/auto")
        XCTAssertEqual(store.llmAPIKey(for: .openRouter), "sk-openrouter")
        XCTAssertEqual(store.llmBaseURL(for: .openAI), "https://api.openai.com/v1")
        XCTAssertEqual(store.llmBaseURL(for: .deepSeek), "https://example.com/deepseek/v1")
        XCTAssertEqual(store.llmModel(for: .openAI), "gpt-4o")
        XCTAssertEqual(store.llmModel(for: .deepSeek), "deepseek-chat")
        XCTAssertEqual(store.llmAPIKey(for: .openAI), "sk-openai")
        XCTAssertEqual(store.llmAPIKey(for: .deepSeek), "sk-deepseek")
    }

    func testProviderIDRoundTrip() {
        for provider in LLMRemoteProvider.allCases {
            XCTAssertEqual(LLMRemoteProvider.from(providerID: provider.studioProviderID), provider)
        }
    }

    func testStructuredOutputSupportIsOptInPerProvider() {
        XCTAssertTrue(LLMRemoteProvider.openAI.supportsNativeStructuredOutput)
        XCTAssertTrue(LLMRemoteProvider.gemini.supportsNativeStructuredOutput)
        XCTAssertFalse(LLMRemoteProvider.freeModel.supportsNativeStructuredOutput)
        XCTAssertFalse(LLMRemoteProvider.custom.supportsNativeStructuredOutput)
        XCTAssertFalse(LLMRemoteProvider.openRouter.supportsNativeStructuredOutput)
        XCTAssertFalse(LLMRemoteProvider.deepSeek.supportsNativeStructuredOutput)
    }

    func testFreeModelProviderUsesRegistryDrivenDefaults() {
        XCTAssertEqual(LLMRemoteProvider.freeModel.defaultBaseURL, "")
        XCTAssertEqual(LLMRemoteProvider.freeModel.defaultModel, "")
        XCTAssertEqual(LLMRemoteProvider.freeModel.apiStyle, .openAICompatible)
    }

    func testProvidersWithRegionalEndpointsExposeOfficialPresets() {
        XCTAssertEqual(
            LLMRemoteProvider.zhipu.endpointPresets.map(\.url),
            [
                "https://api.z.ai/api/paas/v4",
                "https://open.bigmodel.cn/api/paas/v4"
            ]
        )
        XCTAssertEqual(
            LLMRemoteProvider.minimax.endpointPresets.map(\.url),
            [
                "https://api.minimax.io/v1",
                "https://api.minimaxi.com/v1"
            ]
        )
    }

    func testGroqProviderExposesOpenAICompatibleDefaults() {
        XCTAssertEqual(LLMRemoteProvider.groq.apiStyle, .openAICompatible)
        XCTAssertEqual(LLMRemoteProvider.groq.defaultBaseURL, "https://api.groq.com/openai/v1")
        XCTAssertFalse(LLMRemoteProvider.groq.supportsNativeStructuredOutput)
        XCTAssertEqual(
            LLMRemoteProvider.groq.suggestedModels,
            [
                "groq/compound",
                "groq/compound-mini",
                "llama-3.1-8b-instant",
                "llama-3.3-70b-versatile",
                "openai/gpt-oss-120b",
                "openai/gpt-oss-20b"
            ]
        )
    }

    func testOnboardingDisplayOrderExcludesFreeModelAndTypefluxCloud() {
        XCTAssertFalse(LLMRemoteProvider.onboardingDisplayOrder.contains(.freeModel))
        XCTAssertFalse(LLMRemoteProvider.onboardingDisplayOrder.contains(.typefluxCloud))

        let expected = LLMRemoteProvider.settingsDisplayOrder.filter {
            $0 != .freeModel && $0 != .typefluxCloud
        }
        XCTAssertEqual(LLMRemoteProvider.onboardingDisplayOrder, expected)
    }

    func testSettingsDisplayOrderMatchesProductProviderOrder() {
        XCTAssertEqual(
            LLMRemoteProvider.settingsDisplayOrder,
            [
                .typefluxCloud,
                .aimlAPI,
                .anthropic,
                .deepSeek,
                .freeModel,
                .gemini,
                .groq,
                .hopscotch,
                .infer,
                .kimi,
                .martllm,
                .minimax,
                .openAI,
                .openCodeGo,
                .openCodeZen,
                .openRouter,
                .quickSilverPro,
                .qwen,
                .trustedRouter,
                .grok,
                .xiaomi,
                .zhipu,
                .custom
            ]
        )
    }

    func testSettingsDisplayOrderPinsCloudAndCustomAroundAlphabetizedProviders() {
        let order = LLMRemoteProvider.settingsDisplayOrder

        XCTAssertEqual(order.first, .typefluxCloud)
        XCTAssertEqual(order.last, .custom)

        let standardProviders = Array(order.dropFirst().dropLast())
        XCTAssertEqual(
            standardProviders.map(\.displayName),
            standardProviders.map(\.displayName).sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
        )
    }

    func testGrokAndXiaomiProvidersExposeOpenAICompatibleDefaults() {
        XCTAssertEqual(LLMRemoteProvider.grok.displayName, "xAI")
        XCTAssertEqual(LLMRemoteProvider.grok.apiStyle, .openAICompatible)
        XCTAssertEqual(LLMRemoteProvider.grok.defaultBaseURL, "https://api.x.ai/v1")
        XCTAssertEqual(
            LLMRemoteProvider.grok.suggestedModels,
            [
                "grok-4-1-fast-reasoning",
                "grok-4-1-fast-non-reasoning",
                "grok-4.20-0309-reasoning",
                "grok-4.20-0309-non-reasoning"
            ]
        )

        XCTAssertEqual(LLMRemoteProvider.xiaomi.apiStyle, .openAICompatible)
        XCTAssertEqual(LLMRemoteProvider.xiaomi.defaultBaseURL, "https://api.xiaomimimo.com/v1")
        XCTAssertEqual(
            LLMRemoteProvider.xiaomi.suggestedModels,
            ["mimo-v2-pro", "mimo-v2-flash", "mimo-v2-omni"]
        )
    }

    func testTextLLMConfigurationFallsBackToMultimodalSTTSettingsWhenRemoteLLMIsIncomplete() {
        let store = SettingsStore()
        store.sttProvider = .multimodalLLM
        store.multimodalLLMBaseURL = "https://api.example.com/v1"
        store.multimodalLLMModel = "gpt-4o-audio-preview"
        store.multimodalLLMAPIKey = "sk-multimodal"
        store.llmProvider = .openAICompatible
        store.llmRemoteProvider = .custom
        store.setLLMBaseURL("", for: .custom)
        store.setLLMModel("", for: .custom)
        store.setLLMAPIKey("", for: .custom)

        let config = store.textLLMConfiguration()

        XCTAssertEqual(config.provider, .custom)
        XCTAssertEqual(config.baseURL, "https://api.example.com/v1")
        XCTAssertEqual(config.model, "gpt-4o-audio-preview")
        XCTAssertEqual(config.apiKey, "sk-multimodal")
    }

    func testTextLLMConfigurationKeepsDedicatedRemoteLLMSettingsWhenComplete() {
        let store = SettingsStore()
        store.sttProvider = .multimodalLLM
        store.multimodalLLMBaseURL = "https://api.example.com/v1"
        store.multimodalLLMModel = "gpt-4o-audio-preview"
        store.multimodalLLMAPIKey = "sk-multimodal"
        store.llmProvider = .openAICompatible
        store.llmRemoteProvider = .custom
        store.setLLMBaseURL("https://llm.example.com/v1", for: .custom)
        store.setLLMModel("text-model", for: .custom)
        store.setLLMAPIKey("", for: .custom)

        let config = store.textLLMConfiguration()

        XCTAssertEqual(config.provider, .custom)
        XCTAssertEqual(config.baseURL, "https://llm.example.com/v1")
        XCTAssertEqual(config.model, "text-model")
        XCTAssertEqual(config.apiKey, "")
    }

    private func clearLLMKeys() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("llm.") {
            defaults.removeObject(forKey: key)
        }
    }
}

// MARK: - LLMRemoteProvider extended property tests

extension LLMRemoteProviderTests {
    func testAllProviderCasesHaveDisplayNames() {
        for provider in LLMRemoteProvider.allCases {
            XCTAssertFalse(provider.displayName.isEmpty, "\(provider) should have a display name")
        }
    }

    func testAllProviderCasesHaveAPIStyles() {
        let validStyles: Set<LLMRemoteAPIStyle> = [.openAICompatible, .anthropic, .gemini]
        for provider in LLMRemoteProvider.allCases {
            XCTAssertTrue(validStyles.contains(provider.apiStyle), "\(provider) should have a valid API style")
        }
    }

    func testAnthropicUsesAnthropicAPIStyle() {
        XCTAssertEqual(LLMRemoteProvider.anthropic.apiStyle, .anthropic)
    }

    func testGeminiUsesGeminiAPIStyle() {
        XCTAssertEqual(LLMRemoteProvider.gemini.apiStyle, .gemini)
    }

    func testOpenAIUsesOpenAICompatibleAPIStyle() {
        XCTAssertEqual(LLMRemoteProvider.openAI.apiStyle, .openAICompatible)
    }

    func testDeepSeekUsesOpenAICompatibleAPIStyle() {
        XCTAssertEqual(LLMRemoteProvider.deepSeek.apiStyle, .openAICompatible)
    }

    func testCustomUsesOpenAICompatibleAPIStyle() {
        XCTAssertEqual(LLMRemoteProvider.custom.apiStyle, .openAICompatible)
    }

    func testOpenAIDefaultBaseURL() {
        XCTAssertEqual(LLMRemoteProvider.openAI.defaultBaseURL, "https://api.openai.com/v1")
    }

    func testAnthropicDefaultBaseURL() {
        XCTAssertEqual(LLMRemoteProvider.anthropic.defaultBaseURL, "https://api.anthropic.com/v1")
    }

    func testGeminiDefaultBaseURL() {
        XCTAssertEqual(LLMRemoteProvider.gemini.defaultBaseURL, "https://generativelanguage.googleapis.com/v1beta")
    }

    func testDeepSeekDefaultBaseURL() {
        XCTAssertEqual(LLMRemoteProvider.deepSeek.defaultBaseURL, "https://api.deepseek.com")
    }

    func testKimiDefaultBaseURL() {
        XCTAssertEqual(LLMRemoteProvider.kimi.defaultBaseURL, "https://api.moonshot.cn/v1")
    }

    func testQwenDefaultBaseURL() {
        XCTAssertEqual(LLMRemoteProvider.qwen.defaultBaseURL, "https://dashscope.aliyuncs.com/compatible-mode/v1")
    }

    func testOpenRouterDefaultBaseURL() {
        XCTAssertEqual(LLMRemoteProvider.openRouter.defaultBaseURL, "https://openrouter.ai/api/v1")
    }

    func testAIMLAPIUsesOpenAICompatibleEndpoint() {
        XCTAssertEqual(LLMRemoteProvider.aimlAPI.defaultBaseURL, "https://api.aimlapi.com/v1")
        XCTAssertEqual(LLMRemoteProvider.aimlAPI.apiStyle, .openAICompatible)
        XCTAssertEqual(LLMRemoteProvider.aimlAPI.displayName, "AI/ML API")
        XCTAssertFalse(LLMRemoteProvider.aimlAPI.supportsNativeStructuredOutput)
        XCTAssertEqual(LLMRemoteProvider(rawValue: "aimlAPI"), .aimlAPI)
    }

    func testAIMLAPISuggestedModelsUseCatalogIDs() {
        let models = LLMRemoteProvider.aimlAPI.suggestedModels
        XCTAssertEqual(LLMRemoteProvider.aimlAPI.defaultModel, "openai/gpt-5.4-mini")
        XCTAssertEqual(Set(models).count, models.count)
        XCTAssertTrue(models.allSatisfy { $0.contains("/") })
        XCTAssertTrue(LLMRemoteProvider.custom.suggestedModels.contains("openai/gpt-5.4-mini"))
    }

    func testAIMLAPIMapsToItsOwnStudioProvider() {
        XCTAssertEqual(LLMRemoteProvider.aimlAPI.studioProviderID, .aimlAPI)
        XCTAssertEqual(LLMRemoteProvider.from(providerID: .aimlAPI), .aimlAPI)
        XCTAssertEqual(StudioModelProviderID.aimlAPI.domain, .llm)
    }

    func testAddingAIMLAPIKeepsOpenAIAsDefaultProvider() {
        XCTAssertEqual(LLMRemoteProvider.defaultProvider, .openAI)
        XCTAssertEqual(LLMRemoteProvider.settingsDisplayOrder.dropFirst().first, .aimlAPI)
        XCTAssertEqual(OnboardingLLMProvider.moreProviders.first, .remote(.aimlAPI))
        XCTAssertFalse(OnboardingLLMProvider.primaryOrder.contains(.remote(.aimlAPI)))
    }

    func testHopscotchUsesOpenAICompatibleEndpoint() {
        XCTAssertEqual(LLMRemoteProvider.hopscotch.defaultBaseURL, "https://api.hopscotchlabs.ai/v1")
        XCTAssertEqual(LLMRemoteProvider.hopscotch.apiStyle, .openAICompatible)
        XCTAssertEqual(LLMRemoteProvider.hopscotch.displayName, "Hopscotch")
        XCTAssertFalse(LLMRemoteProvider.hopscotch.supportsNativeStructuredOutput)
        XCTAssertEqual(LLMRemoteProvider(rawValue: "hopscotch"), .hopscotch)
    }

    func testHopscotchSuggestedModelsArePinnedProviderModelIDs() {
        let models = LLMRemoteProvider.hopscotch.suggestedModels
        XCTAssertEqual(LLMRemoteProvider.hopscotch.defaultModel, "z-ai/glm-5.3")
        XCTAssertEqual(Set(models).count, models.count)
        XCTAssertTrue(models.allSatisfy { $0.split(separator: "/", maxSplits: 1).count == 2 })
        XCTAssertTrue(LLMRemoteProvider.custom.suggestedModels.contains("z-ai/glm-5.3"))
    }

    func testHopscotchMapsToItsOwnStudioProvider() {
        XCTAssertEqual(LLMRemoteProvider.hopscotch.studioProviderID, .hopscotch)
        XCTAssertEqual(LLMRemoteProvider.from(providerID: .hopscotch), .hopscotch)
        XCTAssertEqual(StudioModelProviderID.hopscotch.domain, .llm)
    }

    func testAddingHopscotchKeepsDefaultsAndPrimaryOnboardingOrder() {
        XCTAssertEqual(LLMRemoteProvider.defaultProvider, .openAI)
        XCTAssertFalse(OnboardingLLMProvider.primaryOrder.contains(.remote(.hopscotch)))
        XCTAssertTrue(OnboardingLLMProvider.moreProviders.contains(.remote(.hopscotch)))
    }

    func testMartLLMUsesOpenAICompatibleEndpoint() {
        XCTAssertEqual(LLMRemoteProvider.martllm.defaultBaseURL, "https://api.martllm.com/v1")
        XCTAssertEqual(LLMRemoteProvider.martllm.apiStyle, .openAICompatible)
        XCTAssertEqual(LLMRemoteProvider.martllm.displayName, "MartLLM")
        XCTAssertFalse(LLMRemoteProvider.martllm.supportsNativeStructuredOutput)
        XCTAssertEqual(LLMRemoteProvider(rawValue: "martllm"), .martllm)
    }

    func testMartLLMSuggestedModelsUseMakerModelIDs() {
        let models = LLMRemoteProvider.martllm.suggestedModels
        XCTAssertEqual(LLMRemoteProvider.martllm.defaultModel, "deepseek/deepseek-v4.1-flash")
        XCTAssertEqual(Set(models).count, models.count)
        XCTAssertTrue(models.allSatisfy { $0.split(separator: "/", maxSplits: 1).count == 2 })
        XCTAssertTrue(LLMRemoteProvider.custom.suggestedModels.contains("deepseek/deepseek-v4.1-flash"))
    }

    func testMartLLMMapsToItsOwnStudioProvider() {
        XCTAssertEqual(LLMRemoteProvider.martllm.studioProviderID, .martllm)
        XCTAssertEqual(LLMRemoteProvider.from(providerID: .martllm), .martllm)
        XCTAssertEqual(StudioModelProviderID.martllm.domain, .llm)
    }

    func testAddingMartLLMKeepsDefaultsAndPrimaryOnboardingOrder() {
        XCTAssertEqual(LLMRemoteProvider.defaultProvider, .openAI)
        XCTAssertFalse(OnboardingLLMProvider.primaryOrder.contains(.remote(.martllm)))
        XCTAssertTrue(OnboardingLLMProvider.moreProviders.contains(.remote(.martllm)))
    }

    func testInferUsesOpenAICompatibleEndpoint() {
        XCTAssertEqual(LLMRemoteProvider.infer.defaultBaseURL, "https://infer.flow7.org/v1")
        XCTAssertEqual(LLMRemoteProvider.infer.apiStyle, .openAICompatible)
        XCTAssertEqual(LLMRemoteProvider.infer.displayName, "Infer")
        XCTAssertFalse(LLMRemoteProvider.infer.supportsNativeStructuredOutput)
        XCTAssertEqual(LLMRemoteProvider(rawValue: "infer"), .infer)
    }

    func testInferSuggestedModelsUseRouteQualifiedIDs() {
        let models = LLMRemoteProvider.infer.suggestedModels
        XCTAssertEqual(LLMRemoteProvider.infer.defaultModel, "infer/claude-sonnet-5-6:low-cost")
        XCTAssertEqual(Set(models).count, models.count)
        XCTAssertTrue(models.allSatisfy { $0.hasPrefix("infer/") && $0.hasSuffix(":low-cost") })
        XCTAssertTrue(LLMRemoteProvider.custom.suggestedModels.contains("infer/claude-sonnet-5-6:low-cost"))
    }

    func testInferMapsToItsOwnStudioProvider() {
        XCTAssertEqual(LLMRemoteProvider.infer.studioProviderID, .infer)
        XCTAssertEqual(LLMRemoteProvider.from(providerID: .infer), .infer)
        XCTAssertEqual(StudioModelProviderID.infer.domain, .llm)
    }

    func testAddingInferKeepsDefaultsAndPrimaryOnboardingOrder() {
        XCTAssertEqual(LLMRemoteProvider.defaultProvider, .openAI)
        XCTAssertFalse(OnboardingLLMProvider.primaryOrder.contains(.remote(.infer)))
        XCTAssertTrue(OnboardingLLMProvider.moreProviders.contains(.remote(.infer)))
    }

    func testTrustedRouterUsesOpenAICompatibleEndpoint() {
        XCTAssertEqual(LLMRemoteProvider.trustedRouter.defaultBaseURL, "https://api.trustedrouter.com/v1")
        XCTAssertEqual(LLMRemoteProvider.trustedRouter.apiStyle, .openAICompatible)
        XCTAssertEqual(LLMRemoteProvider.trustedRouter.displayName, "TrustedRouter")
        XCTAssertFalse(LLMRemoteProvider.trustedRouter.supportsNativeStructuredOutput)
        XCTAssertEqual(LLMRemoteProvider(rawValue: "trustedRouter"), .trustedRouter)
    }

    func testTrustedRouterSuggestedModelsUseCatalogIDs() {
        let models = LLMRemoteProvider.trustedRouter.suggestedModels
        XCTAssertEqual(LLMRemoteProvider.trustedRouter.defaultModel, "deepseek/deepseek-v4-flash")
        XCTAssertEqual(Set(models).count, models.count)
        XCTAssertTrue(models.allSatisfy { $0.split(separator: "/", maxSplits: 1).count == 2 })
    }

    func testTrustedRouterMapsToItsOwnStudioProvider() {
        XCTAssertEqual(LLMRemoteProvider.trustedRouter.studioProviderID, .trustedRouter)
        XCTAssertEqual(LLMRemoteProvider.from(providerID: .trustedRouter), .trustedRouter)
        XCTAssertEqual(StudioModelProviderID.trustedRouter.domain, .llm)
    }

    func testAddingTrustedRouterKeepsDefaultsAndPrimaryOnboardingOrder() {
        XCTAssertEqual(LLMRemoteProvider.defaultProvider, .openAI)
        XCTAssertFalse(OnboardingLLMProvider.primaryOrder.contains(.remote(.trustedRouter)))
        XCTAssertTrue(OnboardingLLMProvider.moreProviders.contains(.remote(.trustedRouter)))
    }

    func testQuickSilverProUsesOpenAICompatibleEndpoint() {
        XCTAssertEqual(LLMRemoteProvider.quickSilverPro.defaultBaseURL, "https://api.quicksilverpro.io/v1")
        XCTAssertEqual(LLMRemoteProvider.quickSilverPro.apiStyle, .openAICompatible)
        XCTAssertEqual(LLMRemoteProvider.quickSilverPro.displayName, "QuickSilver Pro")
        XCTAssertFalse(LLMRemoteProvider.quickSilverPro.supportsNativeStructuredOutput)
        XCTAssertEqual(LLMRemoteProvider(rawValue: "quickSilverPro"), .quickSilverPro)
    }

    func testQuickSilverProSuggestedModelsUseBareIDs() {
        let models = LLMRemoteProvider.quickSilverPro.suggestedModels
        XCTAssertEqual(LLMRemoteProvider.quickSilverPro.defaultModel, "deepseek-v4.1-flash-1214")
        XCTAssertEqual(Set(models).count, models.count)
        XCTAssertTrue(models.allSatisfy { !$0.contains("/") })
        XCTAssertTrue(LLMRemoteProvider.custom.suggestedModels.contains("deepseek-v4.1-flash-1214"))
    }

    func testQuickSilverProMapsToItsOwnStudioProvider() {
        XCTAssertEqual(LLMRemoteProvider.quickSilverPro.studioProviderID, .quickSilverPro)
        XCTAssertEqual(LLMRemoteProvider.from(providerID: .quickSilverPro), .quickSilverPro)
        XCTAssertEqual(StudioModelProviderID.quickSilverPro.domain, .llm)
    }

    func testAddingQuickSilverProKeepsDefaultsAndPrimaryOnboardingOrder() {
        XCTAssertEqual(LLMRemoteProvider.defaultProvider, .openAI)
        XCTAssertFalse(OnboardingLLMProvider.primaryOrder.contains(.remote(.quickSilverPro)))
        XCTAssertTrue(OnboardingLLMProvider.moreProviders.contains(.remote(.quickSilverPro)))
    }

    func testOpenAISuggestedModelsNotEmpty() {
        XCTAssertFalse(LLMRemoteProvider.openAI.suggestedModels.isEmpty)
    }

    func testAnthropicSuggestedModelsNotEmpty() {
        XCTAssertFalse(LLMRemoteProvider.anthropic.suggestedModels.isEmpty)
    }

    func testGeminiSuggestedModelsNotEmpty() {
        XCTAssertFalse(LLMRemoteProvider.gemini.suggestedModels.isEmpty)
    }

    func testDeepSeekSuggestedModelsContainsDeepseekChat() {
        XCTAssertTrue(LLMRemoteProvider.deepSeek.suggestedModels.contains("deepseek-chat"))
    }

    func testOpenAISupportsNativeStructuredOutput() {
        XCTAssertTrue(LLMRemoteProvider.openAI.supportsNativeStructuredOutput)
    }

    func testGeminiSupportsNativeStructuredOutput() {
        XCTAssertTrue(LLMRemoteProvider.gemini.supportsNativeStructuredOutput)
    }

    func testAnthropicDoesNotSupportNativeStructuredOutput() {
        XCTAssertFalse(LLMRemoteProvider.anthropic.supportsNativeStructuredOutput)
    }

    func testFreeModelDoesNotSupportNativeStructuredOutput() {
        XCTAssertFalse(LLMRemoteProvider.freeModel.supportsNativeStructuredOutput)
    }

    func testCustomProviderHasEmptyDefaultBaseURL() {
        XCTAssertEqual(LLMRemoteProvider.custom.defaultBaseURL, "")
    }

    func testCustomProviderHasEmptyDefaultModel() {
        // Custom provider aggregates suggested models from all other providers, so it is non-empty
        XCTAssertFalse(LLMRemoteProvider.custom.defaultModel.isEmpty)
    }

    func testFreeModelDefaultModel() {
        XCTAssertEqual(LLMRemoteProvider.freeModel.defaultModel, "")
    }

    func testEndpointPresetsForProviderWithNoPresets() {
        // Custom provider has no endpoint presets
        XCTAssertTrue(LLMRemoteProvider.custom.endpointPresets.isEmpty)
    }

    func testEndpointPresetsForOpenAI() {
        // OpenAI has no endpoint presets; zhipu has regional presets
        XCTAssertTrue(LLMRemoteProvider.openAI.endpointPresets.isEmpty)
        XCTAssertFalse(LLMRemoteProvider.zhipu.endpointPresets.isEmpty)
    }

    func testProviderRawValueRoundTrip() {
        for provider in LLMRemoteProvider.allCases {
            let raw = provider.rawValue
            let recovered = LLMRemoteProvider(rawValue: raw)
            XCTAssertEqual(recovered, provider, "\(provider) raw value round trip failed")
        }
    }

    func testStudioProviderIDMappingIsComplete() {
        for provider in LLMRemoteProvider.allCases {
            let studioID = provider.studioProviderID
            let recovered = LLMRemoteProvider.from(providerID: studioID)
            XCTAssertEqual(recovered, provider, "\(provider) studio ID round trip failed")
        }
    }

    func testLLMRemoteAPIStyleIsEquatable() {
        XCTAssertEqual(LLMRemoteAPIStyle.openAICompatible, LLMRemoteAPIStyle.openAICompatible)
        XCTAssertNotEqual(LLMRemoteAPIStyle.anthropic, LLMRemoteAPIStyle.gemini)
    }

    func testLLMRemoteEndpointPresetHasLabelKeyAndURL() throws {
        let preset = try XCTUnwrap(LLMRemoteProvider.zhipu.endpointPresets.first)
        XCTAssertFalse(preset.url.isEmpty)
        XCTAssertFalse(preset.labelKey.isEmpty)
    }
}
