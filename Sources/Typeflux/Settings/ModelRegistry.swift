import Foundation

/// A stable reference identifies a model independently of its endpoint and display name.
struct RegisteredModel: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var reference: String = "custom:" + UUID().uuidString.lowercased()
    var vision: Bool?
    var chat: Bool?
    var scenarios: [String]?
    var pricing: CloudModelPricing?
    var contextWindowTokens: Int?
    var maxOutputTokens: Int?
    var reasoning: Bool?
    /// Reasoning efforts a Cloud model offers (`AskReasoningEffort` raw values); nil for
    /// catalogs that predate levels and for the user's own models.
    var reasoningEfforts: [String]? = nil

    var displayName: String { name }

    static func nameAscending(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive],
                    locale: Locale(identifier: "en_US")) == .orderedAscending
    }

    static func alphabetical(_ lhs: Self, _ rhs: Self) -> Bool {
        let order = lhs.name.compare(rhs.name, options: [.caseInsensitive, .diacriticInsensitive],
                                     locale: Locale(identifier: "en_US"))
        return order == .orderedSame ? lhs.reference < rhs.reference : order == .orderedAscending
    }


    var exclusionReason: String? {
        let value = id.lowercased()
        return chat == false || ["embedding", "whisper", "tts", "rerank", "moderation", "dall-e"]
            .contains(where: value.contains)
            ? L("models.notChat") : nil
    }
}

struct RegisteredProvider: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var remote: LLMRemoteProvider?
    var baseURL: String = ""
    var credentialAccount: String?
    var models: [RegisteredModel] = []
    var apiStyle: LLMRemoteAPIStyle?
    var effectiveAPIStyle: LLMRemoteAPIStyle { apiStyle ?? remote?.apiStyle ?? .openAICompatible }
    var supportsProtocolSelection: Bool { !isOllama && (remote == nil || remote == .custom) }
    var isAwaitingModels: Bool { id.hasPrefix("endpoint:") && !baseURL.isEmpty && models.isEmpty }
    var isOllama: Bool {
        id == "ollama"
    }

    /// Settings show configured models, excluding the Cloud compatibility routing alias.
    var configurationModels: [RegisteredModel] {
        isCloud ? models.filter { $0.id != "default" } : models
    }

    var isCloud: Bool {
        remote == .typefluxCloud
    }

    static func connectionURL(name: String, baseURL: String) -> URL? {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: baseURL), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        let scheme = url.scheme?.lowercased()
        let isLocal = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        return scheme == "https" || (scheme == "http" && isLocal) ? url : nil
    }
}

struct ModelRegistry: Codable, Equatable {
    static let storageKey = "models.registry.v2"
    var version = 2
    var providers: [RegisteredProvider] = []

    static func read(_ defaults: UserDefaults) -> ModelRegistry? {
        stored(defaults)?.mergingMissingBuiltInProviders()
    }

    static func stored(_ defaults: UserDefaults) -> ModelRegistry? {
        guard let data = defaults.data(forKey: storageKey) else { return nil }
        guard let registry = try? JSONDecoder().decode(Self.self, from: data), registry.version == 2 else { return nil }
        return registry
    }

    /// New built-in providers must reach people upgrading with an older stored registry.
    func mergingMissingBuiltInProviders() -> ModelRegistry {
        var result = self
        let order = LLMRemoteProvider.settingsDisplayOrder
        let builtInIDs = Set(order.map(\.rawValue))
        for (offset, remote) in order.enumerated() where !result.providers.contains(where: { $0.id == remote.rawValue }) {
            let laterIDs = Set(order.dropFirst(offset + 1).map(\.rawValue))
            let afterBuiltIn = (result.providers.lastIndex { builtInIDs.contains($0.id) } ?? -1) + 1
            let insertionIndex = result.providers.firstIndex { laterIDs.contains($0.id) } ?? afterBuiltIn
            result.providers.insert(Self.builtInProvider(for: remote), at: insertionIndex)
        }
        return result
    }

    private static func builtInProvider(for remote: LLMRemoteProvider) -> RegisteredProvider {
        var provider = RegisteredProvider(id: remote.rawValue, name: remote.displayName, remote: remote)
        if remote == .typefluxCloud {
            provider.models = [.init(
                id: "default",
                name: "Typeflux Cloud",
                reference: "cloud:default",
                vision: true
            )]
        }
        return provider
    }

    func write(_ defaults: UserDefaults) throws {
        try defaults.set(JSONEncoder().encode(self), forKey: Self.storageKey)
    }

    func resolve(_ reference: String) -> (RegisteredProvider, RegisteredModel)? {
        for provider in providers {
            if let model = provider.models.first(where: { $0.reference == reference }) {
                return (provider, model)
            }
        }
        return nil
    }

    /// Preserve custom profile identity and Keychain accounts; never merge endpoints by URL alone.
    static func migrate(settings: SettingsStore, profiles: [AskModelProfile]) -> Self {
        var result = Self()
        for remote in LLMRemoteProvider.settingsDisplayOrder {
            var provider = Self.builtInProvider(for: remote)
            if remote != .typefluxCloud {
                let model = settings.llmModel(for: remote)
                let hasStoredModel = settings.defaults.string(forKey: "llm.remote.\(remote.rawValue).model") != nil
                if !model.isEmpty, hasStoredModel || !settings.llmAPIKey(for: remote).isEmpty ||
                    (settings.llmProvider == .openAICompatible && settings.llmRemoteProvider == remote) {
                    provider.models = [.init(id: model, name: model)]
                }
            }
            result.providers.append(provider)
        }
        let ollamaModels: [RegisteredModel] = settings.ollamaModel.isEmpty ? [] : [.init(
            id: settings.ollamaModel,
            name: settings.ollamaModel
        )]
        result.providers.append(.init(id: "ollama", name: "Ollama", models: ollamaModels))
        for profile in profiles {
            result.providers.append(.init(id: "endpoint:" + profile.id, name: profile.name, baseURL: profile.baseURL,
                                          credentialAccount: "ask-model-" + profile.id,
                                          models: [.init(
                                              id: profile.model,
                                              name: profile.model,
                                              reference: profile.reference
                                          )], apiStyle: profile.apiStyle))
        }
        return result
    }

    func legacyRewriteReference(settings: SettingsStore) -> String? {
        let id = settings.llmProvider == .ollama ? "ollama" : settings.llmRemoteProvider.rawValue
        let model = settings.llmProvider == .ollama ? settings.ollamaModel : settings.llmModel
        return providers.first(where: { $0.id == id })?.models
            .first(where: { $0.id == model || id == "typefluxCloud" })?.reference
    }
}

extension RegisteredProvider {
    func connection(settings: SettingsStore, model: RegisteredModel) -> SettingsStore.TextLLMConfiguration {
        if let remote {
            if remote == .freeModel, let free = FreeLLMModelRegistry.resolve(modelName: model.id) {
                return .init(provider: .freeModel, baseURL: free.baseURL, model: free.modelName, apiKey: free.apiKey)
            }
            return .init(
                provider: remote,
                baseURL: settings.llmBaseURL(for: remote),
                model: remote == .typefluxCloud && model.id != "default" ? model.reference : model.id,
                apiKey: settings.llmAPIKey(for: remote), apiStyle: effectiveAPIStyle
            )
        }
        if isOllama {
            return .init(provider: .custom, baseURL: settings.ollamaBaseURL, model: model.id, apiKey: "")
        }
        return .init(provider: .custom, baseURL: baseURL, model: model.id,
                     apiKey: credentialAccount.flatMap { KeychainTokenStore.getKeychainValue(account: $0) } ?? "",
                     apiStyle: effectiveAPIStyle)
    }
}
