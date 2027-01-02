import Foundation

enum LLMRemoteAPIStyle: String, Codable, CaseIterable, Sendable {
    case openAICompatible
    case anthropic
    case gemini
    case responses
    case unsupported

    static let customChoices: [Self] = [.openAICompatible, .anthropic, .responses]
    var displayName: String {
        switch self {
        case .openAICompatible: "OpenAI Chat Completions"
        case .anthropic: "Anthropic Messages"
        case .responses: "OpenAI Responses"
        case .gemini: "Gemini"
        case .unsupported: L("models.protocolUnsupported")
        }
    }
    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unsupported
    }
}

struct LLMRemoteEndpointPreset: Equatable {
    let labelKey: String
    let url: String
}

enum LLMRemoteProvider: String, CaseIterable, Codable {
    case typefluxCloud
    case freeModel
    case openRouter
    case aimlAPI
    case hopscotch
    case martllm
    case infer
    case trustedRouter
    case quickSilverPro
    case openAI
    case anthropic
    case gemini
    case deepSeek
    case kimi
    case qwen
    case zhipu
    case minimax
    case grok
    case groq
    case xiaomi
    case openCodeZen
    case openCodeGo
    case custom

    static let defaultProvider: LLMRemoteProvider = .openAI

    static var settingsDisplayOrder: [LLMRemoteProvider] {
        let standardProviders = allCases
            .filter { $0 != .typefluxCloud && $0 != .custom }
            .sorted { lhs, rhs in
                lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }

        return [.typefluxCloud] + standardProviders + [.custom]
    }

    static var onboardingDisplayOrder: [LLMRemoteProvider] {
        settingsDisplayOrder.filter {
            $0 != .freeModel && $0 != .typefluxCloud
        }
    }

    var displayName: String {
        switch self {
        case .typefluxCloud:
            L("provider.llm.typefluxCloud")
        case .freeModel:
            L("provider.llm.freeModel")
        case .custom:
            L("provider.llm.custom")
        case .openRouter:
            "OpenRouter"
        case .aimlAPI:
            "AI/ML API"
        case .hopscotch:
            "Hopscotch"
        case .martllm:
            "MartLLM"
        case .infer:
            "Infer"
        case .trustedRouter:
            "TrustedRouter"
        case .quickSilverPro:
            "QuickSilver Pro"
        case .openAI:
            "OpenAI"
        case .anthropic:
            "Anthropic"
        case .gemini:
            "Gemini"
        case .deepSeek:
            "DeepSeek"
        case .kimi:
            "Kimi"
        case .qwen:
            "Qwen"
        case .zhipu:
            "Zhipu"
        case .minimax:
            "MiniMax"
        case .grok:
            "xAI"
        case .groq:
            "Groq"
        case .xiaomi:
            "Xiaomi MiMo"
        case .openCodeZen:
            "OpenCode Zen"
        case .openCodeGo:
            "OpenCode Go"
        }
    }

    var apiStyle: LLMRemoteAPIStyle {
        switch self {
        case .anthropic:
            .anthropic
        case .gemini:
            .gemini
        case .typefluxCloud, .freeModel, .custom, .openRouter, .aimlAPI, .hopscotch, .martllm, .openAI, .deepSeek,
             .kimi, .qwen, .zhipu, .minimax, .grok, .groq, .xiaomi, .openCodeZen, .openCodeGo, .infer, .trustedRouter,
             .quickSilverPro:
            .openAICompatible
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .typefluxCloud:
            ""
        case .freeModel:
            ""
        case .custom:
            ""
        case .openRouter:
            "https://openrouter.ai/api/v1"
        case .aimlAPI:
            "https://api.aimlapi.com/v1"
        case .hopscotch:
            "https://api.hopscotchlabs.ai/v1"
        case .martllm:
            "https://api.martllm.com/v1"
        case .infer:
            "https://infer.flow7.org/v1"
        case .trustedRouter:
            "https://api.trustedrouter.com/v1"
        case .quickSilverPro:
            "https://api.quicksilverpro.io/v1"
        case .openAI:
            "https://api.openai.com/v1"
        case .anthropic:
            "https://api.anthropic.com/v1"
        case .gemini:
            "https://generativelanguage.googleapis.com/v1beta"
        case .deepSeek:
            "https://api.deepseek.com"
        case .kimi:
            "https://api.moonshot.cn/v1"
        case .qwen:
            "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .zhipu:
            "https://open.bigmodel.cn/api/paas/v4"
        case .minimax:
            "https://api.minimax.io/v1"
        case .grok:
            "https://api.x.ai/v1"
        case .groq:
            "https://api.groq.com/openai/v1"
        case .xiaomi:
            "https://api.xiaomimimo.com/v1"
        case .openCodeZen:
            "https://opencode.ai/zen/v1"
        case .openCodeGo:
            "https://opencode.ai/zen/go/v1"
        }
    }

    var endpointPresets: [LLMRemoteEndpointPreset] {
        switch self {
        case .typefluxCloud, .freeModel:
            []
        case .zhipu:
            [
                LLMRemoteEndpointPreset(
                    labelKey: "settings.models.endpointPreset.international",
                    url: "https://api.z.ai/api/paas/v4"
                ),
                LLMRemoteEndpointPreset(
                    labelKey: "settings.models.endpointPreset.china",
                    url: "https://open.bigmodel.cn/api/paas/v4"
                )
            ]
        case .minimax:
            [
                LLMRemoteEndpointPreset(
                    labelKey: "settings.models.endpointPreset.international",
                    url: "https://api.minimax.io/v1"
                ),
                LLMRemoteEndpointPreset(
                    labelKey: "settings.models.endpointPreset.china",
                    url: "https://api.minimaxi.com/v1"
                )
            ]
        default:
            []
        }
    }

    var suggestedModels: [String] {
        switch self {
        case .typefluxCloud:
            return []
        case .custom:
            let allModels = LLMRemoteProvider.allCases
                .filter { $0 != .custom && $0 != .freeModel }
                .flatMap(\.suggestedModels)
            var seen = Set<String>()
            return allModels.filter { seen.insert($0).inserted }
        case .freeModel:
            return FreeLLMModelRegistry.suggestedModelNames
        case .openRouter:
            return [
                "openrouter/auto",
                "openai/gpt-5.4",
                "openai/gpt-5.4-mini",
                "openai/gpt-5.4-nano",
                "anthropic/claude-opus-4.6",
                "anthropic/claude-sonnet-4.6",
                "anthropic/claude-haiku-4.5",
                "google/gemini-3-flash-preview",
                "google/gemini-3.1-pro-preview",
                "google/gemini-3.1-flash-lite-preview",
                "x-ai/grok-4.1-fast",
                "x-ai/grok-4",
                "x-ai/grok-4.20",
                "moonshotai/kimi-k2.5",
                "minimax/minimax-m2.7",
                "z-ai/glm-5-turbo",
                "z-ai/glm-5",
                "z-ai/glm-4.5-air",
                "qwen/qwen3.5-flash-02-23",
                "deepseek/deepseek-v3.2"
            ]
        case .aimlAPI:
            // IDs from GET https://api.aimlapi.com/v1/models?include=all (type openai/chat-completions);
            // every entry supports streaming and tool calls.
            return [
                "openai/gpt-5.4-mini",
                "openai/gpt-5.4-nano",
                "openai/gpt-5-4",
                "anthropic/claude-sonnet-4.6",
                "anthropic/claude-haiku-latest",
                "google/gemini-3.5-flash",
                "google/gemini-3.1-flash-lite",
                "deepseek/deepseek-v4-flash",
                "moonshot/kimi-k2-6",
                "zhipu/glm-5.1",
                "alibaba/qwen3.6-plus",
                "x-ai/grok-4-3"
            ]
        case .hopscotch:
            // Pinned provider/model IDs from GET https://api.hopscotchlabs.ai/v1/models; a bare ID is rejected.
            // Each entry streamed text and returned a tool call through /v1/chat/completions.
            return [
                "z-ai/glm-5.3",
                "z-ai/glm-5.3-flash",
                "google-aistudio/gemini-4-neon",
                "google-aistudio/gemini-3.8-flash",
                "anthropic/claude-sonnet-5-5",
                "anthropic/claude-haiku-5-5"
            ]
        case .martllm:
            // maker/model IDs from GET https://api.martllm.com/v1/models (no key needed);
            // every entry lists "tools" in its supported_parameters.
            return [
                "deepseek/deepseek-v4.1-flash",
                "google/gemini-3.8-flash",
                "z-ai/glm-5.3",
                "moonshotai/kimi-k3",
                "qwen/qwen3.6-plus",
                "minimax/minimax-m3"
            ]
        case .infer:
            // Model IDs from https://infer.flow7.org/api/public/catalog, as infer/<model>:<route>.
            // The low-cost route of each model; :balanced, :stable and :official also work.
            return [
                "infer/claude-sonnet-5-6:low-cost",
                "infer/claude-opus-5-6:low-cost",
                "infer/claude-fable-5-2:low-cost",
                "infer/gpt-6.3-astra:low-cost",
                "infer/gpt-6.2-sol:low-cost",
                "infer/grok-4.7:low-cost"
            ]
        case .trustedRouter:
            // IDs from GET https://api.trustedrouter.com/v1/models; every entry lists tool calls.
            return [
                "deepseek/deepseek-v4-flash",
                "deepseek/deepseek-v4-pro",
                "anthropic/claude-opus-5.6",
                "anthropic/claude-sonnet-5.6",
                "anthropic/claude-haiku-5.5",
                "openai/gpt-6.2-sol",
                "openai/gpt-5.4-mini",
                "google/gemini-4-neon",
                "google/gemini-3.8-flash",
                "x-ai/grok-4.7",
                "qwen/qwen4-max",
                "qwen/qwen3.8-27b",
                "moonshotai/kimi-k3",
                "z-ai/glm-5.3",
                "z-ai/glm-5.3-flash",
                "mistralai/mistral-large-4",
                "minimax/minimax-m4",
                "meta-llama/llama-4-maverick",
                "trustedrouter/auto",
                "trustedrouter/verified"
            ]
        case .quickSilverPro:
            // Bare IDs from GET https://api.quicksilverpro.io/v1/models; every entry
            // lists "tools" in https://quicksilverpro.io/pricing.json.
            return [
                "deepseek-v4.1-flash-1214",
                "glm-5.4",
                "kimi-k3.1-pro",
                "qwen4-max",
                "qwen4-35b-a3b",
                "gpt-6.2-sol"
            ]
        case .openAI:
            return [
                "gpt-5.4",
                "gpt-5.4-mini",
                "gpt-5.4-nano",
                "gpt-5.3-codex"
            ]
        case .anthropic:
            return [
                "claude-opus-4-6",
                "claude-sonnet-4-6",
                "claude-haiku-4-5"
            ]
        case .gemini:
            return [
                "gemini-3.1-pro-preview",
                "gemini-3-flash-preview",
                "gemini-3.1-flash-lite-preview",
                "gemini-2.5-flash",
                "gemini-2.5-pro"
            ]
        case .deepSeek:
            return [
                "deepseek-chat",
                "deepseek-reasoner"
            ]
        case .kimi:
            return [
                "kimi-k2.5",
                "kimi-k2-turbo-preview"
            ]
        case .qwen:
            return [
                "qwen3.6-plus",
                "qwen3-max",
                "qwen3.5-flash"
            ]
        case .zhipu:
            return [
                "glm-5",
                "glm-5-turbo",
                "glm-4.7-flash",
                "glm-4.5-air"
            ]
        case .minimax:
            return [
                "MiniMax-M2.7",
                "MiniMax-M2.7-highspeed"
            ]
        case .grok:
            return [
                "grok-4-1-fast-reasoning",
                "grok-4-1-fast-non-reasoning",
                "grok-4.20-0309-reasoning",
                "grok-4.20-0309-non-reasoning"
            ]
        case .groq:
            return [
                "groq/compound",
                "groq/compound-mini",
                "llama-3.1-8b-instant",
                "llama-3.3-70b-versatile",
                "openai/gpt-oss-120b",
                "openai/gpt-oss-20b"
            ]
        case .xiaomi:
            return [
                "mimo-v2-pro",
                "mimo-v2-flash",
                "mimo-v2-omni"
            ]
        case .openCodeZen:
            return [
                "big-pickle",
                "minimax-m2.5-free",
                "ling-2.6-flash-free",
                "hy3-preview-free",
                "nemotron-3-super-free",
                "gpt-5-nano",
                "gpt-5.5",
                "claude-opus-4-7",
                "gemini-3.1-pro-preview",
                "qwen3.6-plus",
                "minimax-m2.7",
                "glm-5.1",
                "kimi-k2.6"
            ]
        case .openCodeGo:
            return [
                "deepseek-v4-pro",
                "deepseek-v4-flash",
                "qwen3.6-plus",
                "qwen3.5-plus",
                "glm-5.1",
                "glm-5",
                "kimi-k2.6",
                "kimi-k2.5",
                "minimax-m2.7",
                "minimax-m2.5",
                "mimo-v2.5",
                "mimo-v2.5-pro",
                "mimo-v2-pro",
                "mimo-v2-omni"
            ]
        }
    }

    var defaultModel: String {
        suggestedModels.first ?? ""
    }

    /// Names this app to TrustedRouter. Goes by host, so no other endpoint receives it.
    static func appHeaders(for url: URL) -> [String: String] {
        url.host?.lowercased() == "api.trustedrouter.com" ? ["X-Title": "Typeflux"] : [:]
    }

    var supportsNativeStructuredOutput: Bool {
        switch self {
        case .openAI, .gemini:
            true
        case .typefluxCloud, .freeModel, .custom, .openRouter, .aimlAPI, .hopscotch, .martllm, .anthropic, .deepSeek,
             .kimi, .qwen, .zhipu, .minimax, .grok, .groq, .xiaomi, .openCodeZen, .openCodeGo, .infer, .trustedRouter,
             .quickSilverPro:
            false
        }
    }

    var studioProviderID: StudioModelProviderID {
        switch self {
        case .typefluxCloud:
            .typefluxCloud
        case .freeModel:
            .freeModel
        case .custom:
            .customLLM
        case .openRouter:
            .openRouter
        case .aimlAPI:
            .aimlAPI
        case .hopscotch:
            .hopscotch
        case .martllm:
            .martllm
        case .infer:
            .infer
        case .trustedRouter:
            .trustedRouter
        case .quickSilverPro:
            .quickSilverPro
        case .openAI:
            .openAI
        case .anthropic:
            .anthropic
        case .gemini:
            .gemini
        case .deepSeek:
            .deepSeek
        case .kimi:
            .kimi
        case .qwen:
            .qwen
        case .zhipu:
            .zhipu
        case .minimax:
            .minimax
        case .grok:
            .grok
        case .groq:
            .groq
        case .xiaomi:
            .xiaomi
        case .openCodeZen:
            .openCodeZen
        case .openCodeGo:
            .openCodeGo
        }
    }

    static func from(providerID: StudioModelProviderID) -> LLMRemoteProvider? {
        switch providerID {
        case .typefluxCloud:
            .typefluxCloud
        case .freeModel:
            .freeModel
        case .customLLM:
            .custom
        case .openRouter:
            .openRouter
        case .aimlAPI:
            .aimlAPI
        case .hopscotch:
            .hopscotch
        case .martllm:
            .martllm
        case .infer:
            .infer
        case .trustedRouter:
            .trustedRouter
        case .quickSilverPro:
            .quickSilverPro
        case .openAI:
            .openAI
        case .anthropic:
            .anthropic
        case .gemini:
            .gemini
        case .deepSeek:
            .deepSeek
        case .kimi:
            .kimi
        case .qwen:
            .qwen
        case .zhipu:
            .zhipu
        case .minimax:
            .minimax
        case .grok:
            .grok
        case .groq:
            .groq
        case .xiaomi:
            .xiaomi
        case .openCodeZen:
            .openCodeZen
        case .openCodeGo:
            .openCodeGo
        default:
            nil
        }
    }
}
