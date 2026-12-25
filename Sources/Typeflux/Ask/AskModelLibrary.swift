import Combine
import Foundation

struct AskCloudModel: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var vision: Bool?
    var scenarios: [String]?
    var contextWindowTokens: Int?
    var maxOutputTokens: Int?
    var pricing: CloudModelPricing?
    var modelVersion: Int?
    var capabilities: [String: Bool]?
    /// The efforts users may pick, lightest first; absent on older servers.
    var reasoningEfforts: [String]? = nil
    var reference: String {
        "cloud:" + id
    }
}

struct AskModelProfile: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString.lowercased()
    var name: String
    var baseURL: String
    var model: String
    var apiStyle: LLMRemoteAPIStyle?
    var reference: String {
        "custom:" + id
    }

    func validate() throws {
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              RegisteredProvider.connectionURL(name: name, baseURL: baseURL) != nil else {
            throw AskLocalError.message(L("ask.models.invalid"))
        }
    }
}

/// One catalog shared by settings, rewrite routing and conversation selection.
@MainActor
final class AskModelLibrary: ObservableObject {
    static let shared = AskModelLibrary()
    @Published private(set) var registry: ModelRegistry
    @Published var cloud: [AskCloudModel] = [.init(id: "default", name: "Typeflux Cloud")]
    // Feature discovery is independent of the Ask catalog.
    @Published private(set) var rewriteCloud: [AskCloudModel]? = [.init(id: "default", name: "Typeflux Cloud", scenarios: ["rewrite"])]
    @Published var defaultReference: String {
        didSet {
            defaults.set(defaultReference, forKey: "ask.model.default")
            clearSetupDeferralIfConfigured()
        }
    }

    @Published var rewriteReference: String {
        didSet {
            defaults.set(rewriteReference, forKey: "llm.profile.reference")
            clearSetupDeferralIfConfigured()
        }
    }

    @Published var catalogError: String?
    @Published var ollamaAvailable = false
    let automaticallyLoadsCatalog: Bool
    let defaults: UserDefaults
    let catalog: any ProviderModelCatalog
    @Published private(set) var loading = false
    let settings: SettingsStore

    private func clearSetupDeferralIfConfigured() {
        guard settings.onboardingAIDeferred,
              let (askProvider, askModel) = registry.resolve(defaultReference),
              let (rewriteProvider, rewriteModel) = registry.resolve(rewriteReference),
              selectionReason(askModel, provider: askProvider, hasImage: false,
                  loggedIn: AuthState.shared.isLoggedIn) == nil,
              selectionReason(rewriteModel, provider: rewriteProvider, hasImage: false,
                  loggedIn: AuthState.shared.isLoggedIn, scenario: "rewrite") == nil else { return }
        settings.onboardingAIDeferred = false
    }

    var providers: [RegisteredProvider] {
        registry.providers.map { provider in
            var result = provider
            result.models.sort(by: RegisteredModel.alphabetical)
            return result
        }
    }

    /// Empty bundled free catalogs have no configuration UI. Keep their saved
    /// registry entries intact so existing references survive catalog updates.
    var configurationProviders: [RegisteredProvider] {
        providers.filter { $0.remote != .freeModel || !FreeLLMModelRegistry.suggestedModelNames.isEmpty }
    }

    var profiles: [AskModelProfile] {
        Self.readProfiles(defaults)
    }

    init(defaults: UserDefaults = .standard, automaticallyLoadsCatalog: Bool = true,
         catalog: any ProviderModelCatalog = HTTPProviderModelCatalog()) {
        self.defaults = defaults
        rewriteCloud = Self.readRewriteModels(defaults) ?? [.init(id: "default", name: "Typeflux Cloud", scenarios: ["rewrite"])]
        self.catalog = catalog
        self.automaticallyLoadsCatalog = automaticallyLoadsCatalog
        let store = SettingsStore(defaults: defaults)
        settings = store
        let stored = ModelRegistry.stored(defaults)
        let existing = stored?.mergingMissingBuiltInProviders()
        registry = existing ?? (defaults.data(forKey: ModelRegistry.storageKey) == nil
            ? ModelRegistry.migrate(settings: store, profiles: Self.readProfiles(defaults)) : ModelRegistry())
        defaultReference = defaults.string(forKey: "ask.model.default") ?? "cloud:default"
        rewriteReference = defaults.string(forKey: "llm.profile.reference") ?? ""
        if existing == nil, defaults.data(forKey: ModelRegistry.storageKey) == nil {
            do {
                try registry.write(defaults)
                if rewriteReference.isEmpty, defaults.object(forKey: "llm.provider") != nil,
                   let reference = registry.legacyRewriteReference(settings: store) {
                    rewriteReference = reference
                    defaults.set(reference, forKey: "llm.profile.reference")
                }
            } catch { catalogError = error.localizedDescription }
        } else if existing == nil {
            catalogError = L("models.corrupt")
        } else if existing != stored {
            do { try registry.write(defaults) } catch { catalogError = error.localizedDescription }
        }
    }

    /// Refresh a different process's committed preferences without writing them back.
    func reloadFeaturePreferences() {
        if let next = ModelRegistry.read(defaults), next != registry { registry = next }
        let nextDefault = defaults.string(forKey: "ask.model.default") ?? "cloud:default"
        let nextRewrite = defaults.string(forKey: "llm.profile.reference") ?? ""
        if defaultReference != nextDefault { defaultReference = nextDefault }
        if rewriteReference != nextRewrite { rewriteReference = nextRewrite }
        let models = Self.readRewriteModels(defaults) ?? [.init(id: "default", name: "Typeflux Cloud", scenarios: ["rewrite"])]
        if rewriteCloud != models { rewriteCloud = models }
    }

    nonisolated static func readProfiles(_ defaults: UserDefaults) -> [AskModelProfile] {
        if let registry = ModelRegistry.read(defaults) {
            return registry.providers.filter { $0.id.hasPrefix("endpoint:") }.flatMap { provider in
                provider.models.map { model in
                    AskModelProfile(id: String(model.reference.dropFirst("custom:".count)), name: provider.name,
                                    baseURL: provider.baseURL, model: model.id, apiStyle: provider.apiStyle)
                }
            }
        }
        guard let data = defaults.data(forKey: "llm.model.profiles") else { return [] }
        return (try? JSONDecoder().decode([AskModelProfile].self, from: data)) ?? []
    }

    nonisolated static func key(for profile: AskModelProfile) -> String {
        KeychainTokenStore.getKeychainValue(account: "ask-model-" + profile.id) ?? ""
    }

    /// Onboarding may choose its first provider after DI constructs the catalog.
    func adoptLegacySelectionIfNeeded() {
        guard rewriteReference.isEmpty, defaults.object(forKey: "llm.provider") != nil else { return }
        let store = settings
        let providerID = store.llmProvider == .ollama ? "ollama" : store.llmRemoteProvider.rawValue
        let modelID = store.llmProvider == .ollama ? store.ollamaModel : store.llmModel
        guard let provider = providers.first(where: { $0.id == providerID }) else { return }
        do {
            if !provider.isCloud, !modelID.isEmpty {
                try addModels([.init(id: modelID, name: modelID)], providerID: providerID)
            }
            if let reference = registry.legacyRewriteReference(settings: store) {
                rewriteReference = reference
            }
        } catch { catalogError = error.localizedDescription }
    }

    func commit(_ next: ModelRegistry) throws {
        if defaults.data(forKey: ModelRegistry.storageKey) != nil, ModelRegistry.read(defaults) == nil {
            throw AskLocalError.message(L("models.corrupt"))
        }
        try next.write(defaults)
        registry = next
    }

    func addCustomProvider(name: String, baseURL: String, key: String, apiStyle: LLMRemoteAPIStyle) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RegisteredProvider.connectionURL(name: name, baseURL: baseURL) != nil else {
            throw AskLocalError.message(L("models.invalidConnection"))
        }
        let id = UUID().uuidString.lowercased()
        let account = "ask-model-" + id
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard KeychainTokenStore.setKeychainValue(key, account: account) else {
            throw AskLocalError.message(L("ask.models.keychainError"))
        }
        let provider = RegisteredProvider(id: "endpoint:" + id, name: name, baseURL: baseURL, credentialAccount: account,
                                          apiStyle: apiStyle)
        var next = registry
        next.providers.append(provider)
        do {
            try commit(next)
        } catch {
            KeychainTokenStore.deleteKeychainItem(account: account)
            throw error
        }
        return provider.id
    }

    func save(_ profile: AskModelProfile, key: String) throws {
        try profile.validate()
        let account = "ask-model-" + profile.id
        guard KeychainTokenStore.setKeychainValue(key, account: account) else {
            throw AskLocalError.message(L("ask.models.keychainError"))
        }
        var next = registry
        let provider = RegisteredProvider(id: "endpoint:" + profile.id, name: profile.name, baseURL: profile.baseURL,
                                          credentialAccount: account, models: [.init(
                                              id: profile.model,
                                              name: profile.model,
                                              reference: profile.reference
                                          )], apiStyle: profile.apiStyle)
        if let index = next.providers.firstIndex(where: { $0.id == provider.id }) {
            var updated = provider
            updated.models = next.providers[index].models
            if let modelIndex = updated.models.firstIndex(where: { $0.reference == profile.reference }) {
                updated.models[modelIndex].id = profile.model
                updated.models[modelIndex].name = profile.model
            }
            next.providers[index] = updated
        } else {
            next.providers.append(provider)
        }
        try commit(next)
    }

    var configuredProfile: AskModelProfile? {
        guard settings.llmProvider == .openAICompatible, settings.llmRemoteProvider != .typefluxCloud,
              settings.llmRemoteProvider.apiStyle == .openAICompatible else { return nil }
        let profile = AskModelProfile(name: settings.llmRemoteProvider.displayName + " · " + settings.llmModel,
                                      baseURL: settings.llmBaseURL, model: settings.llmModel)
        return (try? profile.validate()) == nil ? nil : profile
    }

    func importConfiguredProfile() throws {
        guard let profile = configuredProfile else { throw AskLocalError.message(L("ask.models.invalid")) }
        if profiles.contains(where: { $0.baseURL == profile.baseURL && $0.model == profile.model }) {
            return
        }
        try save(profile, key: settings.llmAPIKey)
    }

    func remove(_ profile: AskModelProfile) {
        guard let (provider, model) = registry.resolve(profile.reference) else { return }
        do { try removeModel(model.reference, providerID: provider.id) } catch {
            catalogError = error.localizedDescription
        }
    }

    func addModels(_ models: [RegisteredModel], providerID: String) throws {
        var next = registry
        guard let index = next.providers.firstIndex(where: { $0.id == providerID }) else { throw unavailable() }
        for var model in models {
            model.id = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.id.isEmpty else { throw AskLocalError.message(L("ask.models.invalid")) }
            if !next.providers[index].models.contains(where: { $0.id == model.id }) {
                next.providers[index].models.append(model)
            }
        }
        try commit(next)
    }

    func removeModel(_ reference: String, providerID: String) throws {
        var next = registry
        guard let index = next.providers.firstIndex(where: { $0.id == providerID }) else { throw unavailable() }
        next.providers[index].models.removeAll { $0.reference == reference }
        // Keep both scene references and credentials. A deleted model never selects a replacement.
        try commit(next)
    }

    /// Records what the user confirmed a model supports, e.g. `\.vision` or `\.reasoning`.
    func setCapability(_ capability: WritableKeyPath<RegisteredModel, Bool?>, _ value: Bool,
                       reference: String, providerID: String) throws {
        var next = registry
        guard let index = next.providers.firstIndex(where: { $0.id == providerID }),
              let modelIndex = next.providers[index].models.firstIndex(where: { $0.reference == reference })
        else { throw unavailable() }
        next.providers[index].models[modelIndex][keyPath: capability] = value
        try commit(next)
    }

    func updateConnection(_ provider: RegisteredProvider, baseURL: String, key: String, apiStyle: LLMRemoteAPIStyle? = nil) throws {
        var next = registry
        guard let index = next.providers.firstIndex(where: { $0.id == provider.id }) else { throw unavailable() }
        if provider.supportsProtocolSelection, let apiStyle { next.providers[index].apiStyle = apiStyle }
        if let remote = provider.remote {
            settings.setLLMBaseURL(baseURL, for: remote)
            settings.setLLMAPIKey(key, for: remote)
        } else if provider.isOllama {
            settings.ollamaBaseURL = baseURL
            ollamaAvailable = false
        } else {
            guard let account = provider.credentialAccount,
                  KeychainTokenStore.setKeychainValue(key, account: account) else {
                throw AskLocalError.message(L("ask.models.keychainError"))
            }
            next.providers[index].baseURL = baseURL
        }
        try commit(next)
        objectWillChange.send()
    }

    func connection(_ provider: RegisteredProvider, model: RegisteredModel? = nil) -> SettingsStore
        .TextLLMConfiguration {
        provider.connection(settings: settings, model: model ?? provider.models.first ?? .init(id: "", name: ""))
    }

    func unavailableReason(_ provider: RegisteredProvider, loggedIn: Bool) -> String? {
        if provider.isCloud {
            return loggedIn ? nil : L("models.login")
        }
        if provider.isOllama && !ollamaAvailable {
            return L("models.ollamaMissing")
        }
        // Availability never needs a custom endpoint's secret. Keep Keychain reads
        // in actual requests and the connection editor, outside SwiftUI rendering.
        let baseURL: String = if let remote = provider.remote {
            settings.llmBaseURL(for: remote)
        } else {
            provider.isOllama ? settings.ollamaBaseURL : provider.baseURL
        }
        if baseURL.isEmpty {
            return L("models.endpointMissing")
        }
        if let remote = provider.remote, remote != .custom, remote != .freeModel,
           settings.llmAPIKey(for: remote).isEmpty {
            return L("models.keyMissing")
        }
        return provider.models.isEmpty ? L("models.noModels") : nil
    }

    /// The first usable model of the user's own providers. With images, only one known to
    /// read them unless `confirmedVision` is false.
    func firstLocalReference(hasImage: Bool, confirmedVision: Bool = true) -> String? {
        selectableProviders(loggedIn: false, hasImage: hasImage, confirmedVision: confirmedVision)
            .first?.models.first?.reference
    }

    func sortedProviders(loggedIn: Bool) -> [RegisteredProvider] {
        ModelAvailability.sorted(providers) { unavailableReason($0, loggedIn: loggedIn) == nil }
    }

    /// Picker contents, not the editable configuration catalog. Preserve stable references.
    func selectableProviders(loggedIn: Bool, hasImage: Bool, scenario: String = "ask",
                             confirmedVision: Bool = false) -> [RegisteredProvider] {
        providers.compactMap { provider in
            guard unavailableReason(provider, loggedIn: loggedIn) == nil else { return nil }
            var available = presentationProvider(provider, scenario: scenario)
            let hidesDefaultAlias = available.explicitCloudDefault != nil
            available.models = available.models.filter {
                (!hidesDefaultAlias || $0.reference != "cloud:default")
                    && $0.exclusionReason == nil && ($0.scenarios?.contains(scenario) ?? true)
                    && (!hasImage || Self.acceptsImages($0, provider: provider, confirmedOnly: confirmedVision))
            }
            return available.models.isEmpty ? nil : available
        }
    }

    func selectionReason(_ model: RegisteredModel, provider: RegisteredProvider, hasImage: Bool,
                         loggedIn: Bool, scenario: String = "ask", confirmedVision: Bool = false) -> String? {
        if provider.isCloud, scenario == "rewrite", let rewriteCloud,
           !rewriteCloud.contains(where: { $0.reference == model.reference }) { return L("ask.models.unavailable") }
        let model = provider.isCloud && scenario == "rewrite"
            ? (rewriteCloud?.first(where: { $0.reference == model.reference })?.registered ?? model) : model
        if model.scenarios?.contains(scenario) == false { return L("ask.models.unavailable") }
        if let reason = unavailableReason(provider, loggedIn: loggedIn) {
            return reason
        }
        if let reason = model.exclusionReason {
            return reason
        }
        if hasImage, !Self.acceptsImages(model, provider: provider, confirmedOnly: confirmedVision) {
            return L(model.effectiveVision == false ? "models.noVision" : "models.unknownVision")
        }
        return nil
    }

    /// Whether images may be sent to a model. Known vision models always; the user's
    /// own models of unknown support too, unless `confirmedOnly`: they get one try,
    /// and a failure brings up the image recovery card. Cloud models follow the catalog.
    static func acceptsImages(_ model: RegisteredModel, provider: RegisteredProvider, confirmedOnly: Bool) -> Bool {
        switch model.effectiveVision {
        case true?: return true
        case false?: return false
        case nil: return !confirmedOnly && !provider.isCloud
        }
    }

    func name(for reference: String, scenario: String = "ask") -> String {
        if scenario == "rewrite", let model = rewriteCloud?.first(where: { $0.reference == reference }) {
            return model.registered.name
        }
        if let (_, model) = registry.resolve(reference) {
            return model.name
        }
        return L("ask.models.unavailable")
    }

    func unavailable() -> AskLocalError {
        .message(L("ask.models.unavailable"))
    }
}

extension AskModelLibrary {
    func loadModels(provider: RegisteredProvider) async throws -> [RegisteredModel] {
        if provider.isCloud {
            guard let token = AuthState.shared.accessToken else { throw AskLocalError.message(L("models.login")) }
            return try await AskAPIClient().models(token: token).map(\.registered)
        }
        if provider
            .remote == .freeModel {
            return FreeLLMModelRegistry.suggestedModelNames.map { .init(id: $0, name: $0) }
        }
        return try await catalog.models(provider: provider, connection: connection(provider))
    }

    func probeOllama() async {
        guard let provider = providers.first(where: \.isOllama) else { return }
        do { _ = try await catalog.models(provider: provider, connection: connection(provider)); ollamaAvailable = true
        } catch { ollamaAvailable = false }
    }

    /// Apply the same authoritative capabilities to both the picker and request validation.
    func replaceCloudModels(_ askModels: [AskCloudModel]) throws {
        var next = registry
        if let index = next.providers.firstIndex(where: \.isCloud) {
            next.providers[index].models = askModels.map(\.registered)
        } else {
            next.providers.append(.init(id: LLMRemoteProvider.typefluxCloud.rawValue, name: "Typeflux Cloud",
                                        remote: .typefluxCloud, models: askModels.map(\.registered)))
        }
        try commit(next)
        cloud = askModels
        catalogError = nil
    }

    nonisolated static let rewriteCatalogKey = "cloud.textModels"

    nonisolated static func readRewriteModels(_ defaults: UserDefaults) -> [AskCloudModel]? {
        defaults.data(forKey: rewriteCatalogKey).flatMap { try? JSONDecoder().decode([AskCloudModel].self, from: $0) }
    }

    func replaceRewriteModels(_ models: [AskCloudModel]?) throws {
        if let models { defaults.set(try JSONEncoder().encode(models), forKey: Self.rewriteCatalogKey) }
        else { defaults.removeObject(forKey: Self.rewriteCatalogKey) }
        rewriteCloud = models ?? [.init(id: "default", name: "Typeflux Cloud", scenarios: ["rewrite"])]
    }

    func refresh(api: any AskAPI = AskAPIClient(), token: String?) async {
        guard !loading, let token else { return }
        loading = true
        defer { loading = false }
        do {
            let askModels = try await api.models(token: token, scenario: "ask")
            try Task.checkCancellation()
            try replaceCloudModels(askModels)
            let textModels = try await api.featureModels(feature: "text-rewrite", token: token)
            try Task.checkCancellation()
            try replaceRewriteModels(textModels)
        } catch is CancellationError {
            return
        } catch { catalogError = L("ask.models.catalogError") }
    }
}
