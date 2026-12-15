import Foundation
import TypefluxChat

/// Authenticated conversations execute on this Mac. The server's history copy
/// is observation-only; neither synchronization nor observation can advance a run.
actor AskDeviceAPI: AskAPI {
    typealias AccountResolver = @Sendable (String) async throws -> String
    typealias EngineFactory = @Sendable (String, URL) -> AskLocalEngine

    private struct Journal: Codable {
        var pending: [String: AskDeviceSnapshot] = [:]
        var acknowledged: [String: Int64] = [:]
        var deleted: Set<String> = []
        var legacy: Set<String> = []
        var replicas: Set<String> = []
        var adopting: Set<String> = []
    }

    private struct Account {
        let engine: AskLocalEngine
        let lease: AskConversationDirectoryLease?
        let directory: URL
        var journal: Journal
    }

    let requiresExclusiveAccess: Bool
    private let root: URL
    private let legacy: any AskAPI
    private let transport: any AskDeviceTransporting
    private let resolveAccount: AccountResolver
    private let refreshToken: (@Sendable (String) async -> String?)?
    private let factory: EngineFactory
    private var accounts: [String: Account] = [:]
    private var tokens: [String: String] = [:]
    private var tokenOwners: [String: String] = [:]
    private var reconstructedOutboxes: Set<String> = []
    private var workers: [String: Task<Void, Never>] = [:]
    private var failures: Set<String> = []
    private var retryAfter: [String: [String: Date]] = [:]
    private var retryDelay: [String: Int] = [:]

    init(root: URL, legacy: any AskAPI, transport: any AskDeviceTransporting = AskDeviceTransport(),
         resolveAccount: @escaping AccountResolver,
         refreshToken: (@Sendable (String) async -> String?)? = nil,
         requiresExclusiveAccess: Bool = false, factory: @escaping EngineFactory) {
        self.requiresExclusiveAccess = requiresExclusiveAccess
        self.root = root; self.legacy = legacy; self.transport = transport
        self.resolveAccount = resolveAccount; self.factory = factory
        self.refreshToken = refreshToken
    }

    private func account(_ token: String) async throws -> String {
        let owner: String
        if let resolved = try? await resolveAccount(token) {
            owner = resolved
            tokenOwners[token] = owner
            tokens[owner] = token
        } else if let bound = tokenOwners[token], let fresh = await refreshToken?(bound),
                  await (try? resolveAccount(fresh)) == bound {
            // A previously admitted local call may finish after JWT rotation.
            // Refresh only within that same currently authenticated account.
            owner = bound; tokens[owner] = fresh; tokenOwners[fresh] = owner
        } else { throw AuthError.unauthorized }
        guard AskStorageIdentifier.isValid(owner), !token.isEmpty else { throw AuthError.unauthorized }
        let engine = try openAccount(owner)
        if reconstructedOutboxes.insert(owner).inserted {
            do {
                try await engine.restoreImageTracking(excluding: accounts[owner]?.journal.deleted ?? [])
                try await reconstructOutbox(owner: owner, engine: engine)
            } catch {
                reconstructedOutboxes.remove(owner)
                throw error
            }
        }
        startWorker(owner)
        return owner
    }

    private func reconstructOutbox(owner: String, engine: AskLocalEngine) async throws {
        // Recover a crash between saving an engine result and queuing its sync.
        var offset = 0
        while true {
            let page = try await engine.list(token: "", offset: offset)
            for item in page {
                let value = try await engine.conversation(id: item.id, token: "")
                queue(value, owner: owner)
            }
            offset += page.count
            if page.count < 50 { break }
        }
    }

    /// Resume only local image receipts when the host restores authentication.
    /// Opening here does not start the conversation history outbox.
    func imageAccountDidChange(token: String?) async {
        let owner: String?
        if let token { owner = try? await resolveAccount(token) } else { owner = nil }
        guard !Task.isCancelled else { return }
        for (key, account) in accounts where key != owner {
            guard !Task.isCancelled else { return }
            await account.engine.pauseImageTrackingForAccountChange()
        }
        if !Task.isCancelled, let owner, let engine = try? openAccount(owner) {
            try? await engine.restoreImageTracking(excluding: accounts[owner]?.journal.deleted ?? [])
        }
    }

    private func openAccount(_ owner: String) throws -> AskLocalEngine {
        if let account = accounts[owner] { return account.engine }
        guard AskStorageIdentifier.isValid(owner) else { throw AuthError.unauthorized }
        let directory = root.appendingPathComponent(owner, isDirectory: true)
        // Acquire before reading the outbox or constructing an engine. A
        // second process must not upload, adopt or delete using stale state.
        let lease = try requiresExclusiveAccess ? AskConversationDirectoryLease(directory: directory) : nil
        let file = directory.appendingPathComponent("sync.json")
        // A corrupt synchronization journal must not silently resurrect
        // deleted history. Execution snapshots remain untouched on failure.
        let journal: Journal = if FileManager.default.fileExists(atPath: file.path) {
            try AskCoding.decoder().decode(Journal.self, from: Data(contentsOf: file))
        } else { Journal() }
        let engine = factory(owner, directory.appendingPathComponent("conversations", isDirectory: true))
        accounts[owner] = Account(
            engine: engine,
            lease: lease,
            directory: directory,
            journal: journal
        )
        return engine
    }

    private func persist(_ owner: String) throws {
        guard let account = accounts[owner] else { return }
        try FileManager.default.createDirectory(at: account.directory, withIntermediateDirectories: true)
        // The engine already owns the durable content. Keep only identities and
        // revisions here, rather than rewriting every offline attachment on each
        // step. Deletion tombstones remain durable after the engine file is gone.
        var journal = account.journal
        for id in journal.pending.keys {
            journal.pending[id]?.conversation = nil
        }
        try AskPrivateFile.write(AskCoding.encoder().encode(journal),
                                 to: account.directory.appendingPathComponent("sync.json"))
    }

    private func queue(_ value: AskConversation, owner: String) {
        guard let device = value.run?.deviceId, !device.isEmpty,
              accounts[owner]?.journal.deleted.contains(value.id) == false,
              accounts[owner]?.journal.adopting.contains(value.id) == false,
              value.revision > (accounts[owner]?.journal.acknowledged[value.id] ?? 0),
              value.revision > (accounts[owner]?.journal.pending[value.id]?.revision ?? 0) else { return }
        accounts[owner]?.journal.pending[value.id] = .init(
            deviceId: device,
            revision: value.revision,
            conversation: value
        )
        // A sync-journal failure never rolls back committed execution. The next
        // launch reconstructs pending snapshots from the engine's own files.
        do { try persist(owner) } catch { failures.insert(owner) }
        startWorker(owner)
    }

    private func startWorker(_ owner: String) {
        guard workers[owner] == nil, accounts[owner]?.journal.pending.isEmpty == false else { return }
        workers[owner] = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.synchronizeOne(owner) else { return }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    private func synchronizeOne(_ owner: String) async -> Double? {
        if let fresh = await refreshToken?(owner), await (try? resolveAccount(fresh)) == owner {
            tokens[owner] = fresh; tokenOwners[fresh] = owner
        }
        guard !Task.isCancelled, let token = tokens[owner], await (try? resolveAccount(token)) == owner,
              let pending = accounts[owner]?.journal.pending, !pending.isEmpty else {
            workers[owner] = nil
            return nil
        }
        guard let (id, queued) = pending.first(where: { (retryAfter[owner]?[$0.key] ?? .distantPast) <= Date() })
        else { return 1 }
        do {
            var snapshot = queued
            if !snapshot.deleted, snapshot.conversation == nil, let engine = accounts[owner]?.engine {
                let value = try await engine.conversation(id: id, token: "")
                guard accounts[owner]?.journal.pending[id]?.deleted != true else { return 0 }
                guard value.revision >= snapshot.revision else { throw AskLocalError.message(L("ask.cache.failed")) }
                snapshot = .init(deviceId: snapshot.deviceId, revision: value.revision, conversation: value)
            }
            try await transport.put(id: id, snapshot: snapshot, token: token)
            try Task.checkCancellation()
            let acknowledged = max(accounts[owner]?.journal.acknowledged[id] ?? 0, snapshot.revision)
            accounts[owner]?.journal.acknowledged[id] = acknowledged
            if let current = accounts[owner]?.journal.pending[id], current.revision <= snapshot.revision,
               current.deleted == snapshot.deleted { accounts[owner]?.journal.pending[id] = nil }
            try persist(owner)
            retryAfter[owner]?[id] = nil
            if accounts[owner]?.journal.pending.isEmpty == true { failures.remove(owner) }
            retryDelay[owner] = 1
            // Pick up posted charges after a completed turn even if its panel is closed.
            if snapshot.conversation?.run?.isActive == false, let account = accounts[owner] {
                try? await refreshBilling(id: id, account: account, owner: owner, token: token)
            }
        } catch {
            failures.insert(owner)
            let delay = retryDelay[owner] ?? 1
            retryAfter[owner, default: [:]][id] = Date().addingTimeInterval(TimeInterval(delay))
            retryDelay[owner] = min(60, delay * 2)
        }
        return 0
    }

    func shutdown() {
        for task in workers.values {
            task.cancel()
        }
        workers.removeAll()
        tokens.removeAll()
        tokenOwners.removeAll()
    }

    func hasPendingSynchronization(token: String) async throws -> Bool {
        let owner = try await account(token)
        return accounts[owner]?.journal.pending.isEmpty == false || failures.contains(owner)
    }

    func historySyncStatus(token: String) async -> AskHistorySyncStatus {
        guard let owner = try? await account(token), let pending = accounts[owner]?.journal.pending,
              !pending.isEmpty else { return .idle }
        if let retries = retryAfter[owner], retries.keys.contains(where: { pending[$0] != nil }) { return .retrying }
        return .uploading
    }

    private func ensureAvailable(_ id: String, owner: String) throws -> AskLocalEngine {
        guard AskStorageIdentifier.isValid(id), let account = accounts[owner],
              !account.journal.deleted.contains(id) else {
            throw AskLocalError.message(L("ask.local.notFound"))
        }
        return account.engine
    }

    private func localValue(_ id: String, owner: String) async throws -> AskConversation? {
        let engine = try ensureAvailable(id, owner: owner)
        do { return try await engine.conversation(id: id, token: "") }
        catch let AskLocalError.message(message) where message == L("ask.local.notFound") { return nil }
    }

    private func commit(_ value: AskConversation, owner: String) async -> AskConversation {
        if let engine = accounts[owner]?.engine, await !(engine.isTemporary(value.id)) { queue(value, owner: owner) }
        return value
    }

    func list(token: String, offset: Int) async throws -> [AskConversationSummary] {
        let owner = try await account(token)
        guard let engine = accounts[owner]?.engine else { throw AuthError.unauthorized }
        var local: [AskConversationSummary] = [], pageOffset = 0
        while true {
            let page = try await engine.list(token: "", offset: pageOffset)
            local += page; pageOffset += page.count
            if page.count < 50 { break }
        }
        var remote: [AskConversationSummary] = []
        let needed = max(0, offset) + 50
        do {
            while true {
                try Task.checkCancellation()
                let page = try await transport.list(token: token, offset: remote.count)
                remote += page
                if page.count < 50 { break }
                let merged = Self.mergedHistory(local: local, remote: remote,
                                                deleted: accounts[owner]?.journal.deleted ?? [])
                // Remote pages are newest first. Once the page boundary is older
                // than the requested rows, no unseen row can change this result.
                // The service breaks date ties by ascending ID, as does the merge.
                if merged.count >= needed, let boundary = page.last {
                    let lastNeeded = merged[needed - 1]
                    if boundary.updatedAt < lastNeeded.updatedAt
                        || (boundary.updatedAt == lastNeeded.updatedAt && boundary.id >= lastNeeded.id) { break }
                }
            }
        } catch is CancellationError { throw CancellationError()
        } catch {
            // Older servers still expose legacy history. Failure to list either
            // service cannot hide or interrupt device-owned conversations.
            remote = await (try? legacy.list(token: token, offset: 0)) ?? []
            failures.insert(owner)
        }
        guard try await resolveAccount(token) == owner else { throw CancellationError() }
        let sorted = Self.mergedHistory(local: local, remote: remote,
                                        deleted: accounts[owner]?.journal.deleted ?? [])
        return Array(sorted.dropFirst(max(0, offset)).prefix(50))
    }

    private static func mergedHistory(local: [AskConversationSummary], remote: [AskConversationSummary],
                                      deleted: Set<String>) -> [AskConversationSummary] {
        // Concurrent uploads can move a row across offset-page boundaries.
        // Deduplicate those rows rather than trapping on a repeated identity.
        var byID = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 })
        for item in local {
            byID[item.id] = item
        }
        return byID.values.filter { !deleted.contains($0.id) }
            .sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }

    func conversation(id: String, token: String) async throws -> AskConversation {
        let owner = try await account(token)
        if let value = try await localValue(id, owner: owner) { return value }
        if let snapshot = try await transport.snapshot(id: id, token: token), var value = snapshot.conversation {
            accounts[owner]?.journal.replicas.insert(id)
            try persist(owner)
            // Another device runs it: say which, so the window can show it read-only.
            value.hostDeviceId = snapshot.deviceId
            value.hostDeviceName = snapshot.deviceName
            return value
        }
        let value = try await legacy.conversation(id: id, token: token)
        accounts[owner]?.journal.legacy.insert(id)
        try persist(owner)
        return value
    }

    func send(conversationId id: String, request: AskSendRequest, token: String) async throws -> AskConversation {
        let owner = try await account(token)
        let engine = try ensureAvailable(id, owner: owner)
        if try await localValue(id, owner: owner) == nil {
            guard accounts[owner]?.journal.replicas.contains(id) != true
            else { throw AskLocalError.message(L("ask.tool.otherDevice")) }
            if request.deviceCreate == true {
                if Self.runsInCloud(request) { return try await sendToCloud(id, request: request, owner: owner, token: token) }
            } else {
                _ = try await conversation(id: id, token: token)
                guard accounts[owner]?.journal.legacy.contains(id) == true
                else { throw AskLocalError.message(L("ask.tool.otherDevice")) }
                if try await isCloudChat(id, owner: owner, token: token) {
                    return try await sendToCloud(id, request: request, owner: owner, token: token)
                }
            }
        }
        try await adoptLegacy(id, owner: owner, device: request.deviceId, token: token)
        return try await commit(engine.send(conversationId: id, request: request, token: ""), owner: owner)
    }

    /// A chat that opens on a Typeflux Cloud model runs in Typeflux Cloud, so any device
    /// can continue it. Work, and chats on the user's own models, run on this Mac.
    static func runsInCloud(_ request: AskSendRequest) -> Bool {
        request.kind.map(AskConversationKind.init(stored:)) == .chat
            && (request.modelRef ?? "cloud:default").hasPrefix("cloud:")
    }

    private func sendToCloud(_ id: String, request: AskSendRequest, owner: String,
                             token: String) async throws -> AskConversation {
        let value = try await legacy.send(conversationId: id, request: request, token: token)
        accounts[owner]?.journal.legacy.insert(id)
        try persist(owner)
        return value
    }

    /// A server conversation that is a chat stays in Typeflux Cloud: it is never adopted
    /// by this Mac, so other devices can keep continuing it. Server conversations from
    /// before kinds keep their existing adoption on the next message.
    private func isCloudChat(_ id: String, owner: String, token: String) async throws -> Bool {
        guard try await localValue(id, owner: owner) == nil,
              accounts[owner]?.journal.legacy.contains(id) == true else { return false }
        let value = try await legacy.conversation(id: id, token: tokens[owner] ?? token)
        return value.kind.map(AskConversationKind.init(stored:)) == .chat
    }

    private func adoptLegacy(
        _ id: String,
        owner: String,
        device: String,
        token: String,
        sameDevice: Bool = false
    ) async throws {
        let engine = try ensureAvailable(id, owner: owner)
        guard accounts[owner]?.journal.replicas.contains(id) != true
        else { throw AskLocalError.message(L("ask.tool.otherDevice")) }
        if try await localValue(id, owner: owner) == nil, accounts[owner]?.journal.legacy.contains(id) == true {
            let value = try await legacy.conversation(id: id, token: tokens[owner] ?? token)
            guard value.run?.isActive != true,
                  value.run?.needsRecoveryInspection != true else { throw AskLocalError.message(L("ask.local.busy")) }
            if sameDevice, let run = value.run,
               run.deviceId != device { throw AskLocalError.message(L("ask.tool.otherDevice")) }
            accounts[owner]?.journal.adopting.insert(id)
            try persist(owner)
            try await engine.importLegacy(value)
        }
        if accounts[owner]?.journal.adopting.contains(id) == true {
            var seed = try await engine.conversation(id: id, token: "")
            seed.run?.deviceId = device
            let claim = AskDeviceSnapshot(deviceId: device, revision: seed.revision, conversation: seed)
            // This one-time migration is confirmed before dispatch. All later
            // task progress uses the independent, nonblocking outbox.
            do { try await transport.put(id: id, snapshot: claim, token: tokens[owner] ?? token) }
            catch let ChatAPIError.server("ASK_CONFLICT", message) {
                // A definite rejection leaves the old owner in charge. A lost
                // response instead retains the adoption intent for safe retry.
                try await engine.delete(conversationId: id, token: "")
                accounts[owner]?.journal.adopting.remove(id)
                try persist(owner)
                throw ChatAPIError.server(code: "ASK_CONFLICT", message: message)
            }
            accounts[owner]?.journal.acknowledged[id] = seed.revision
            accounts[owner]?.journal.adopting.remove(id)
            try persist(owner)
        }
    }

    /// Existing active server runs retain their original route until they settle.
    /// Replicas fetched from device history are never execution seeds.
    private func execution(_ id: String, owner: String) async throws -> (any AskAPI, String) {
        let engine = try ensureAvailable(id, owner: owner)
        guard accounts[owner]?.journal.adopting.contains(id) != true
        else { throw AskLocalError.message(L("ask.local.conflict")) }
        guard accounts[owner]?.journal.replicas.contains(id) != true
        else { throw AskLocalError.message(L("ask.tool.otherDevice")) }
        if try await localValue(id, owner: owner) != nil { return (engine, "") }
        if accounts[owner]?.journal.legacy.contains(id) == true, let token = tokens[owner] { return (legacy, token) }
        throw AskLocalError.message(L("ask.tool.otherDevice"))
    }

    func inferenceResult(conversationId id: String, request: AskInferenceResult,
                         token: String) async throws -> AskConversation {
        let owner = try await account(token), (api, route) = try await execution(id, owner: owner)
        let value = try await api.inferenceResult(conversationId: id, request: request, token: route)
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func readBatch(conversationId: String, runId: String, calls: [AskToolCall], token: String,
                   execute: @escaping AskReadBatchExecutor) async throws -> AskConversation? {
        let owner = try await account(token), (api, route) = try await execution(conversationId, owner: owner)
        guard route.isEmpty else { return nil }
        guard let value = try await api.readBatch(conversationId: conversationId, runId: runId, calls: calls,
                                                  token: route, execute: execute) else { return nil }
        return await commit(value, owner: owner)
    }

    func result(conversationId id: String, request: AskToolResultRequest,
                token: String) async throws -> AskConversation {
        let owner = try await account(token), (api, route) = try await execution(id, owner: owner)
        let value = try await api.result(conversationId: id, request: request, token: route)
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func cancel(conversationId: String, runId: String, token: String) async throws -> AskConversation {
        try await cancel(conversationId: conversationId, runId: runId, partial: nil, token: token)
    }

    func cancel(conversationId id: String, runId: String, partial: AskInferenceResult?,
                token: String) async throws -> AskConversation {
        let owner = try await account(token), (api, route) = try await execution(id, owner: owner)
        let value = try await api.cancel(conversationId: id, runId: runId, partial: partial, token: route)
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func retry(conversationId: String, runId: String, deviceId: String, modelRef: String?,
               token: String) async throws -> AskConversation {
        try await retry(
            conversationId: conversationId,
            runId: runId,
            deviceId: deviceId,
            modelRef: modelRef,
            maxSteps: nil,
            token: token
        )
    }

    func retry(
        conversationId id: String,
        runId: String,
        deviceId: String,
        modelRef: String?,
        maxSteps: Int?,
        token: String
    ) async throws -> AskConversation {
        let owner = try await account(token)
        if try await localValue(id, owner: owner) == nil { _ = try await conversation(id: id, token: token) }
        if try await !isCloudChat(id, owner: owner, token: token) {
            try await adoptLegacy(id, owner: owner, device: deviceId, token: token, sameDevice: true)
        }
        let (api, route) = try await execution(id, owner: owner)
        let value = try await api.retry(
            conversationId: id,
            runId: runId,
            deviceId: deviceId,
            modelRef: modelRef,
            maxSteps: maxSteps,
            token: route
        )
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func regenerate(conversationId id: String, request: AskRegenerateRequest,
                    token: String) async throws -> AskConversation {
        let owner = try await account(token)
        if try await localValue(id, owner: owner) == nil { _ = try await conversation(id: id, token: token) }
        if try await !isCloudChat(id, owner: owner, token: token) {
            try await adoptLegacy(id, owner: owner, device: request.deviceId, token: token)
        }
        let (api, route) = try await execution(id, owner: owner)
        let value = try await api.regenerate(conversationId: id, request: request, token: route)
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func steer(conversationId id: String, request: AskSteerRequest, token: String) async throws -> AskConversation {
        let owner = try await account(token), (api, route) = try await execution(id, owner: owner)
        let value = try await api.steer(conversationId: id, request: request, token: route)
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func recover(conversationId id: String, request: AskRecoveryRequest, token: String) async throws -> AskConversation {
        let owner = try await account(token), (api, route) = try await execution(id, owner: owner)
        let value = try await api.recover(conversationId: id, request: request, token: route)
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func resume(conversationId id: String, runId: String, token: String) async throws -> AskConversation {
        let owner = try await account(token), (api, route) = try await execution(id, owner: owner)
        let value = try await api.resume(conversationId: id, runId: runId, token: route)
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func imageResultSnapshot(id: String, token: String) async throws -> AskConversation {
        let owner = try await resolveAccount(token)
        let engine = try ensureAvailable(id, owner: owner)
        let value = try await engine.conversation(id: id, token: "")
        guard try await resolveAccount(token) == owner else { throw CancellationError() }
        return value
    }

    func checkImageResult(_ target: AskImageResultTarget, token: String) async throws -> AskConversation {
        let owner = try await resolveAccount(token)
        // Lookup only an already-open account engine. This path does not fetch,
        // adopt or upload a conversation or start history/billing work.
        let engine = try ensureAvailable(target.conversationId, owner: owner)
        return try await engine.checkImageResult(target, owner: owner, token: token)
    }

    func updateTitle(id: String, request: AskTitleRequest, token: String) async throws -> AskConversation {
        let owner = try await account(token), (api, route) = try await execution(id, owner: owner)
        let value = try await api.updateTitle(id: id, request: request, token: route)
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func keep(conversationId id: String, token: String) async throws -> AskConversation {
        let owner = try await account(token), (api, route) = try await execution(id, owner: owner)
        let value = try await api.keep(conversationId: id, token: route)
        return route.isEmpty ? await commit(value, owner: owner) : value
    }

    func usage(id: String, runId: String?, cursor: Int64?, token: String) async throws -> AskUsagePage {
        let owner = try await account(token), (api, route) = try await execution(id, owner: owner)
        let page = try await api.usage(id: id, runId: runId, cursor: cursor, token: route)
        guard route.isEmpty, let account = accounts[owner] else { return page }
        let visible = page.items.filter { $0.modelRef.hasPrefix("cloud:") && $0.status != "confirmed" }.compactMap(\.billingKey)
        try await refreshBilling(id: id, account: account, owner: owner, token: token, visible: visible)
        return try await account.engine.usage(id: id, runId: runId, cursor: cursor, token: "")
    }

    private func refreshBilling(id: String, account: Account, owner: String, token: String, visible: [String] = []) async throws {
        try Task.checkCancellation()
        let pending = try await account.engine.pendingBillingKeys(id: id)
        var seen = Set<String>()
        let keys = Array((visible + pending).filter { seen.insert($0).inserted }.prefix(100))
        guard !keys.isEmpty else { return }
        let receipts = (try? await transport.billingReceipts(keys: keys, token: tokens[owner] ?? token)) ?? []
        try Task.checkCancellation()
        guard accounts[owner]?.engine === account.engine else { throw CancellationError() }
        try await account.engine.reconcileUsage(id: id, receipts: receipts)
    }

    func models(token: String) async throws -> [AskCloudModel] {
        try await legacy.models(token: token)
    }

    func models(token: String, scenario: String) async throws -> [AskCloudModel] {
        try await legacy.models(
            token: token,
            scenario: scenario
        )
    }

    func featureModels(feature: String,
                       token: String) async throws -> [AskCloudModel]? {
        try await legacy.featureModels(
            feature: feature,
            token: token
        )
    }

    func purgeMemory(token: String) async throws {
        let owner = try await account(token)
        try await accounts[owner]?.engine.purgeMemory(token: "")
        try await legacy.purgeMemory(token: token)
    }

    /// Adopts a conversation that was kept on this Mac, then synchronizes it like any
    /// conversation this Mac runs. It must be settled and new to this account.
    func importConversation(_ value: AskConversation, token: String) async throws -> AskConversation {
        let owner = try await account(token)
        let engine = try ensureAvailable(value.id, owner: owner)
        guard try await localValue(value.id, owner: owner) == nil,
              accounts[owner]?.journal.legacy.contains(value.id) != true,
              accounts[owner]?.journal.replicas.contains(value.id) != true
        else { throw AskLocalError.message(L("ask.local.conflict")) }
        try await engine.importLegacy(value)
        let imported = try await engine.conversation(id: value.id, token: "")
        queue(imported, owner: owner)
        return imported
    }

    func delete(conversationId id: String, token: String) async throws {
        let owner = try await account(token)
        let engine = try ensureAvailable(id, owner: owner)
        if await engine.isTemporary(id) {
            try await engine.delete(conversationId: id, token: "")
            return
        }
        if let value = try await localValue(id, owner: owner), let device = value.run?.deviceId {
            accounts[owner]?.journal.deleted.insert(id)
            accounts[owner]?.journal.pending[id] = .init(deviceId: device, revision: value.revision + 1, deleted: true)
            try persist(owner)
            try await engine.delete(conversationId: id, token: "")
            startWorker(owner)
        } else if accounts[owner]?.journal.legacy.contains(id) == true {
            try await legacy.delete(conversationId: id, token: token)
        } else { throw AskLocalError.message(L("ask.tool.otherDevice")) }
    }
}
