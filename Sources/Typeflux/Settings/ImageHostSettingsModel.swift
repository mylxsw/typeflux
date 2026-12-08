import Foundation

/// A host being added or edited in the sheet, with the secret typed so far.
struct ImageHostDraft: Equatable {
    var host: ImageHost
    /// What the user typed; empty keeps the stored secret when there is one.
    var secret = ""
    /// The last four characters of the stored secret, when there is one.
    var storedSecretSuffix: String?
    var isNew: Bool
    var makeDefault: Bool

    enum Problem: Equatable {
        case endpoint, bucket, accessKeyID, secret
    }

    var problems: [Problem] {
        var problems: [Problem] = []
        if (try? host.resolvedEndpoint()) == nil { problems.append(.endpoint) }
        let bucket = host.bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        if bucket.isEmpty || bucket.contains("/") || bucket.contains(" ") { problems.append(.bucket) }
        if host.accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append(.accessKeyID) }
        if secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, storedSecretSuffix == nil {
            problems.append(.secret)
        }
        return problems
    }

    var canSave: Bool { problems.isEmpty }

    /// Whether the sheet calls the endpoint wrong. An untouched preset template (R2's `<account-id>`) is left
    /// for the user to fill in rather than flagged; Save stays off until it is valid.
    var showsEndpointError: Bool {
        !host.endpoint.isEmpty && host.endpoint != host.provider.preset.endpoint && problems.contains(.endpoint)
    }

    /// Picking another provider fills in its endpoint, region and defaults, unless the user changed them.
    mutating func apply(_ provider: ImageHostProvider) {
        let previous = host.provider.preset
        let next = provider.preset
        if host.endpoint.isEmpty || host.endpoint == previous.endpoint { host.endpoint = next.endpoint }
        if host.region.isEmpty || host.region == previous.region { host.region = next.region }
        host.usesPathStyle = next.usesPathStyle
        host.setsPublicReadACL = next.setsPublicReadACL
        if host.name.isEmpty || host.name == host.provider.displayName { host.name = provider.displayName }
        host.provider = provider
    }
}

/// Settings → General → Screenshot → Image hosts.
@MainActor
final class ImageHostSettingsModel: ObservableObject {
    enum TestState: Equatable {
        case idle
        case testing
        case succeeded(TimeInterval)
        case failed(String)
    }

    @Published private(set) var settings: ImageHostSettings
    @Published var draft: ImageHostDraft?
    @Published private(set) var draftTest: TestState = .idle
    /// Tests started from a row's menu.
    @Published private(set) var rowTests: [UUID: TestState] = [:]
    @Published var pendingDeletion: ImageHost?

    let store: ImageHostSettingsStore
    private let client: ImageHostClient
    private var observer: NSObjectProtocol?
    private var draftTestTask: Task<Void, Never>?

    init(store: ImageHostSettingsStore,
         client: ImageHostClient = ImageHostClient(transport: URLSessionImageHostTransport(timeout: 20))) {
        self.store = store
        self.client = client
        settings = store.settings
        observer = NotificationCenter.default.addObserver(forName: ImageHostSettingsStore.didChange, object: store,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func reload() {
        let current = store.settings
        if current != settings { settings = current }
    }

    // MARK: - Hosts

    func add(_ provider: ImageHostProvider = .r2) {
        let host = ImageHost(name: provider.displayName, provider: provider, bucket: "", accessKeyID: "")
        draft = ImageHostDraft(host: host, isNew: true, makeDefault: settings.hosts.isEmpty)
        draftTest = .idle
    }

    func edit(_ id: UUID) {
        guard let host = settings.hosts.first(where: { $0.id == id }) else { return }
        draft = ImageHostDraft(host: host, storedSecretSuffix: store.secret(for: id).map { String($0.suffix(4)) },
                               isNew: false, makeDefault: settings.defaultHost?.id == id)
        draftTest = .idle
    }

    /// A copy with a new name and no secret; the user types the secret again.
    func duplicate(_ id: UUID) {
        guard let original = settings.hosts.first(where: { $0.id == id }) else { return }
        var copy = original
        copy.id = UUID()
        copy.name = L("imageHost.settings.copyName", original.displayName)
        copy.lastCheck = nil
        copy.lastUsed = nil
        var draft = ImageHostDraft(host: copy, isNew: true, makeDefault: false)
        draft.secret = store.secret(for: id) ?? ""
        self.draft = draft
        draftTest = .idle
    }

    func setDefault(_ id: UUID) {
        store.update { $0.defaultHostID = id }
        reload()
    }

    func confirmDelete(_ id: UUID) {
        pendingDeletion = settings.hosts.first { $0.id == id }
    }

    func delete(_ id: UUID) {
        store.remove(id)
        rowTests[id] = nil
        pendingDeletion = nil
        reload()
    }

    func test(_ id: UUID) {
        guard let host = settings.hosts.first(where: { $0.id == id }) else { return }
        guard let secret = store.secret(for: id), !secret.isEmpty else {
            rowTests[id] = .failed(ImageHostError.missingSecret.message)
            return
        }
        rowTests[id] = .testing
        let client = client
        Task { [weak self] in
            let state = await Self.run(client, host: host, secret: secret)
            guard let self else { return }
            rowTests[id] = state
            record(state, for: id)
        }
    }

    // MARK: - Sheet

    func cancelDraft() {
        draftTestTask?.cancel()
        draftTestTask = nil
        draft = nil
        draftTest = .idle
    }

    func testDraft() {
        guard let draft, draft.canSave else { return }
        let secret = draft.secret.isEmpty ? store.secret(for: draft.host.id) ?? "" : draft.secret
        draftTest = .testing
        let client = client
        let host = Self.normalized(draft.host)
        draftTestTask?.cancel()
        draftTestTask = Task { [weak self] in
            let state = await Self.run(client, host: host, secret: secret)
            guard !Task.isCancelled, let self else { return }
            draftTest = state
        }
    }

    @discardableResult
    func saveDraft() -> Bool {
        guard let draft, draft.canSave else { return false }
        var host = Self.normalized(draft.host)
        if case .succeeded = draftTest { host.lastCheck = .init(succeeded: true, date: Date()) }
        let secret = draft.secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty { store.setSecret(secret, for: host.id) }
        store.update { $0.save(host, makeDefault: draft.makeDefault) }
        cancelDraft()
        reload()
        return true
    }

    // MARK: - Upload options

    func setCopyFormat(_ format: UploadLinkFormat) { store.update { $0.copyFormat = format }; reload() }
    func setImageFormat(_ format: UploadImageFormat) { store.update { $0.imageFormat = format }; reload() }
    func setKeepsLocalCopy(_ keeps: Bool) { store.update { $0.keepsLocalCopy = keeps }; reload() }

    // MARK: - Helpers

    /// Trims what was typed; a bare host name becomes an https endpoint.
    static func normalized(_ host: ImageHost) -> ImageHost {
        var host = host
        host.name = host.name.trimmingCharacters(in: .whitespacesAndNewlines)
        host.endpoint = host.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while host.endpoint.hasSuffix("/") { host.endpoint.removeLast() }
        host.region = host.region.trimmingCharacters(in: .whitespacesAndNewlines)
        host.bucket = host.bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        host.accessKeyID = host.accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
        host.customDomain = host.customDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        host.pathTemplate = host.pathTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.pathTemplate.isEmpty { host.pathTemplate = ImageHost.defaultPathTemplate }
        return host
    }

    private static func run(_ client: ImageHostClient, host: ImageHost, secret: String) async -> TestState {
        do {
            let time = try await client.testConnection(
                host, credentials: S3Credentials(accessKeyID: host.accessKeyID, secretAccessKey: secret)
            )
            return .succeeded(time)
        } catch {
            return .failed(ImageHostError.from(error).message)
        }
    }

    private func record(_ state: TestState, for id: UUID) {
        let succeeded: Bool
        switch state {
        case .succeeded: succeeded = true
        case .failed: succeeded = false
        case .idle, .testing: return
        }
        store.update { $0.record(.init(succeeded: succeeded, date: Date()), for: id, used: false) }
        reload()
    }
}
