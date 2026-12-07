import AppKit
import Combine
import SwiftUI
import TypefluxMediaProtocol
import UniformTypeIdentifiers

/// Application icons survive launcher sessions. File and folder icons are kept
/// only while the launcher is visible and are versioned by the search index.
@MainActor
final class AskLauncherIconCache {
    final class Revision: ObservableObject {
        @Published private(set) var value = 0
        @Published private(set) var retry = 0
        func advance() { value &+= 1 }
        func retryMissing() { retry &+= 1 }
    }
    private struct WeakRevision { weak var value: Revision? }
    private struct Key: Hashable {
        let icon: MediaNativeIcon
        let revision: Date?
        var isPrivate: Bool { !AskLauncherIconCache.eligible(icon) }
        init(_ icon: MediaNativeIcon, revision: Date? = nil) {
            self.icon = icon
            self.revision = AskLauncherIconCache.eligible(icon) ? nil : revision
        }
    }
    private struct Entry {
        let result: AskFilePreviewPDF.Result
        let expires: Date?
    }
    private struct Pending {
        let task: Task<AskFilePreviewPDF.Result, Error>
        let authorization: MediaWorker.Authorization?
        var clients: Set<UUID>
    }

    private var entries: [Key: Entry] = [:]
    private var revisions: [Key: WeakRevision] = [:]
    private var applicationOrder: [Key] = []
    private var fileOrder: [Key] = []
    private var pending: [Key: Pending] = [:]
    private var prefetchTasks: [Key: (id: UUID, task: Task<Void, Never>)] = [:]
    private var applicationPrefetch: Set<Key> = []
    private var filePrefetch: Set<Key> = []
    private var applicationWarmup: Task<Void, Never>?
    private var diskPreload: Task<Void, Never>?
    private var diskPreloadKeys: Set<Key> = []
    private var applicationWarmupKeys: Set<Key> = []
    private var applicationWarmupGeneration = UUID()
    private var applicationFingerprints: [String: String] = [:]
    private var generation = UUID()
    private var fileGeneration = UUID()
    private let decode: AskNativeIconDecoding?
    private let worker: MediaWorker
    private let capacity: Int
    private let fileCapacity: Int
    private let lifetime: TimeInterval
    private let diskCache: AskLauncherIconDiskCache?
    private let immediateLookup: @MainActor (MediaNativeIcon, Bool) -> NSImage?

    init(capacity: Int = 512, fileCapacity: Int = 48, lifetime: TimeInterval = 300,
         immediateLookup: @escaping @MainActor (MediaNativeIcon, Bool) -> NSImage? = AskLauncherIconCache.systemIcon,
         worker: MediaWorker = .previews, decode: AskNativeIconDecoding? = nil,
         diskCache: AskLauncherIconDiskCache? = nil) {
        self.capacity = capacity; self.fileCapacity = fileCapacity
        self.lifetime = lifetime; self.immediateLookup = immediateLookup; self.decode = decode
        self.worker = worker; self.diskCache = diskCache
    }

    /// Retina pixels for the 56-point application grid; documents remain compact.
    nonisolated static func pixelEdge(for icon: MediaNativeIcon) -> Int {
        eligible(icon) ? 112 : 56
    }

    nonisolated static func eligible(_ icon: MediaNativeIcon) -> Bool {
        icon.kind == .application ||
            (icon.kind == .file && ["app", "appex", "prefpane"].contains(
                URL(fileURLWithPath: icon.value).pathExtension.lowercased()))
    }

    func cached(_ icon: MediaNativeIcon, revision: Date? = nil) -> AskFilePreviewPDF.Result? {
        guard Self.eligible(icon, revision: revision) else { return nil }
        let key = Key(icon, revision: revision)
        guard let entry = entries[key] else { return nil }
        guard entry.expires.map({ $0 > Date() }) ?? true else {
            entries[key] = nil
            if key.isPrivate { fileOrder.removeAll { $0 == key } }
            else { applicationOrder.removeAll { $0 == key } }
            return nil
        }
        return entry.result
    }

    func revision(for icon: MediaNativeIcon, modified: Date? = nil) -> Revision {
        let key = Key(icon, revision: modified)
        if let current = revisions[key]?.value { return current }
        let current = Revision()
        revisions[key] = WeakRevision(value: current)
        if revisions.count > capacity + fileCapacity {
            revisions = revisions.filter { $0.value.value != nil }
        }
        return current
    }

    nonisolated static func eligible(_ icon: MediaNativeIcon, revision: Date?) -> Bool {
        eligible(icon) || (revision != nil && icon.kind == .file && icon.value.hasPrefix("/"))
    }

    /// Resolve the visible search row before publication. Application bundles
    /// keep their exact icon; documents use their system type icon, so reading a
    /// slow or malformed file never blocks the launcher.
    func immediate(_ icon: MediaNativeIcon, revision: Date? = nil, folder: Bool = false) -> AskFilePreviewPDF.Result? {
        guard Self.eligible(icon, revision: revision) else { return nil }
        if let result = cached(icon, revision: revision) { return result }
        if diskCache != nil, !Key(icon, revision: revision).isPrivate,
           let fingerprint = applicationFingerprints[icon.value], !fingerprint.isEmpty { return nil }
        guard !Task.isCancelled, (try? icon.validate()) != nil else { return nil }
        let key = Key(icon, revision: revision), currentGeneration = generation, currentFileGeneration = fileGeneration
        guard let image = immediateLookup(icon, folder), !Task.isCancelled, generation == currentGeneration,
              !key.isPrivate || fileGeneration == currentFileGeneration else { return nil }
        if let completed = cached(icon, revision: revision) { return completed }
        guard let result = Self.rasterized(image, edge: Self.pixelEdge(for: icon)), !Task.isCancelled, generation == currentGeneration,
              !key.isPrivate || fileGeneration == currentFileGeneration else { return nil }
        if let completed = cached(icon, revision: revision) { return completed }
        remember(result, for: key)
        return result
    }

    private static func systemIcon(_ icon: MediaNativeIcon, folder: Bool) -> NSImage? {
        switch icon.kind {
        case .application:
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: icon.value) else { return nil }
            return NSWorkspace.shared.icon(forFile: url.path)
        case .file:
            if eligible(icon) { return NSWorkspace.shared.icon(forFile: icon.value) }
            if folder { return NSWorkspace.shared.icon(for: .folder) }
            let type = UTType(filenameExtension: URL(fileURLWithPath: icon.value).pathExtension) ?? .data
            return NSWorkspace.shared.icon(for: type)
        case .fileExtension, .type:
            return nil
        }
    }

    private static func rasterized(_ image: NSImage, edge: Int) -> AskFilePreviewPDF.Result? {
        var bounds = CGRect(x: 0, y: 0, width: edge, height: edge)
        guard let source = image.cgImage(forProposedRect: &bounds, context: nil, hints: nil),
              let context = CGContext(data: nil, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: edge * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: bounds)
        guard let raster = context.makeImage() else { return nil }
        return .init(images: [raster], numbers: [], pages: 0)
    }

    func load(_ icon: MediaNativeIcon, revision: Date? = nil,
              authorization: MediaWorker.Authorization? = nil) async throws -> AskFilePreviewPDF.Result {
        guard Self.eligible(icon, revision: revision) else { throw MediaFailure.invalidProtocol }
        try Task.checkCancellation()
        if let result = cached(icon, revision: revision) { return result }
        let key = Key(icon, revision: revision)
        let currentFingerprint = applicationFingerprints[icon.value]
        let currentGeneration = generation
        let currentFileGeneration = fileGeneration
        if let diskCache, !key.isPrivate, let currentFingerprint, !currentFingerprint.isEmpty,
           let result = await diskCache.load(path: icon.value, fingerprint: currentFingerprint) {
            try Task.checkCancellation()
            guard generation == currentGeneration,
                  applicationFingerprints[icon.value] == currentFingerprint else { throw CancellationError() }
            if let completed = cached(icon, revision: revision) { return completed }
            remember(result, for: key)
            return result
        }
        try Task.checkCancellation()
        guard generation == currentGeneration, applicationFingerprints[icon.value] == currentFingerprint,
              !key.isPrivate || fileGeneration == currentFileGeneration else { throw CancellationError() }
        if let result = cached(icon, revision: revision) { return result }
        if decode == nil, let authorization, !worker.permits(authorization) { throw MediaFailure.unavailable }
        let client = UUID()
        let task: Task<AskFilePreviewPDF.Result, Error>
        let original: MediaWorker.Authorization?
        if let previous = pending[key], let authorization = previous.authorization, !worker.permits(authorization) {
            pending.removeValue(forKey: key)?.task.cancel()
        }
        if var current = pending[key] {
            original = current.authorization
            current.clients.insert(client); pending[key] = current; task = current.task
        } else {
            original = decode == nil ? (authorization ?? worker.authorization()) : nil
            if let original, !worker.permits(original) { throw MediaFailure.unavailable }
            task = Task { [decode, worker] in
                try Task.checkCancellation()
                if let original, !worker.permits(original) { throw MediaFailure.unavailable }
                if let decode { return try await decode(icon) }
                return try await AskFinderIcon.decode(icon, edge: Self.pixelEdge(for: icon), worker: worker, authorization: original)
            }
            pending[key] = Pending(task: task, authorization: original, clients: [client])
        }
        return try await withTaskCancellationHandler {
            do {
                let result = try await task.value
                try Task.checkCancellation()
                guard generation == currentGeneration,
                      applicationFingerprints[icon.value] == currentFingerprint,
                      !key.isPrivate || fileGeneration == currentFileGeneration else { throw CancellationError() }
                if let original, !worker.permits(original) { throw MediaFailure.unavailable }
                guard result.images.count == 1, let image = result.images.first,
                      image.width > 0, image.height > 0, image.width <= Self.pixelEdge(for: icon), image.height <= Self.pixelEdge(for: icon) else {
                    throw MediaFailure.invalidProtocol
                }
                if let completed = cached(icon, revision: revision) {
                    release(key, client: client)
                    return completed
                }
                remember(result, for: key)
                if let diskCache, !key.isPrivate, let currentFingerprint, !currentFingerprint.isEmpty {
                    Task.detached(priority: .utility) {
                        await diskCache.store(result, path: icon.value, fingerprint: currentFingerprint)
                    }
                }
                release(key, client: client)
                return result
            } catch {
                release(key, client: client)
                throw error
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.release(key, client: client) }
        }
    }

    /// Memory-only accepted consumer snapshot; never performs the synchronous system lookup.
    func nativeIconBatch(_ icon: MediaNativeIcon, revision: Date?) -> AskNativeIconPreparation.Batch {
        let currentGeneration = generation, currentFileGeneration = fileGeneration
        let key = Key(icon, revision: revision), completed = cached(icon, revision: revision)
        let currentFingerprint = applicationFingerprints[icon.value]
        let worker = worker
        let original = completed == nil && decode == nil ? worker.authorization() : nil
        let current: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self, !Task.isCancelled, self.generation == currentGeneration,
                  self.applicationFingerprints[icon.value] == currentFingerprint,
                  !key.isPrivate || self.fileGeneration == currentFileGeneration else { return false }
            return self.diskCache != nil || (original.map { worker.permits($0) } ?? true)
        }
        return .init(decode: { [self] in
            guard current() else { throw MediaFailure.unavailable }
            if let completed { return completed }
            let result = try await load(icon, revision: revision, authorization: original)
            guard current() else { throw MediaFailure.unavailable }
            return result
        }, isCurrent: current)
    }

    /// Visible projections can start a fresh request after Services restores the helper.
    func previewServiceBecameReady() {
        suspendApplicationWarmup()
        cancelPrefetch()
        for (key, revision) in revisions {
            if cached(key.icon, revision: key.revision) == nil { revision.value?.retryMissing() }
        }
    }

    /// Replace stale-query prefetches. Returned handles let owners collect accepted work.
    /// Visible rows sharing a request keep it alive.
    @discardableResult func prefetch(_ icons: [MediaNativeIcon], limit: Int = 12) -> [Task<Void, Never>] {
        let ordered = Array(icons.filter(Self.eligible).prefix(min(capacity, max(0, limit)))).map { Key($0) }
        return updatePrefetch(ordered, privateFiles: false)
    }

    /// Fill the application cache off the main thread while the launcher is open.
    /// Visible rows can share an in-flight decode.
    func warmApplications(_ icons: [MediaNativeIcon]) {
        var seen: Set<Key> = []
        let ordered = icons.filter(Self.eligible).map { Key($0) }
            .filter { seen.insert($0).inserted }.prefix(capacity)
        let wanted = Set(ordered)
        guard wanted != applicationWarmupKeys ||
                (applicationWarmup == nil && ordered.contains(where: { cached($0.icon) == nil })) else { return }
        applicationWarmup?.cancel()
        applicationWarmupKeys = wanted
        applicationWarmupGeneration = UUID()
        let currentGeneration = applicationWarmupGeneration
        applicationWarmup = Task { [weak self] in
            for key in ordered {
                guard !Task.isCancelled, let self else { return }
                guard self.cached(key.icon) == nil else { continue }
                _ = try? await self.load(key.icon)
            }
            if self?.applicationWarmupGeneration == currentGeneration { self?.applicationWarmup = nil }
        }
    }

    /// Load only existing on-disk application icons while the launcher is idle.
    /// Missing icons are still decoded on demand when the launcher opens.
    func preloadApplications(_ icons: [MediaNativeIcon]) {
        guard let diskCache else { return }
        var seen: Set<Key> = []
        let ordered = Array(icons.filter(Self.eligible).map { Key($0) }
            .filter { seen.insert($0).inserted }.prefix(capacity))
        let wanted = Set(ordered)
        guard wanted != diskPreloadKeys ||
                (diskPreload == nil && ordered.contains(where: { cached($0.icon) == nil })) else { return }
        diskPreload?.cancel()
        diskPreloadKeys = wanted
        let currentGeneration = generation
        diskPreload = Task { [weak self] in
            for key in ordered {
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                guard self.cached(key.icon) == nil,
                      let fingerprint = self.applicationFingerprints[key.icon.value], !fingerprint.isEmpty else { continue }
                guard let result = await diskCache.load(path: key.icon.value, fingerprint: fingerprint) else { continue }
                guard !Task.isCancelled, self.generation == currentGeneration,
                      self.applicationFingerprints[key.icon.value] == fingerprint else { return }
                if self.cached(key.icon) == nil { self.remember(result, for: key) }
            }
            self?.diskPreload = nil
        }
    }

    /// Discard only icons whose indexed bundle changed or disappeared.
    func reconcileApplications(_ applications: [AskAppEntry]) {
        var next: [String: String] = [:]
        for app in applications { next[app.url.path] = app.iconFingerprint }
        if next != applicationFingerprints, !next.isEmpty,
           next.values.allSatisfy({ !$0.isEmpty }), let diskCache {
            Task.detached(priority: .utility) { await diskCache.prune(keeping: next) }
        }
        let changed = applicationFingerprints.keys.filter { next[$0] != applicationFingerprints[$0] }
        guard !changed.isEmpty else {
            applicationFingerprints = next
            return
        }
        suspendApplicationWarmup()
        diskPreload?.cancel(); diskPreload = nil; diskPreloadKeys.removeAll()
        applicationWarmupKeys.removeAll()
        for path in changed {
            let key = Key(.init(kind: .file, value: path))
            entries[key] = nil
            applicationOrder.removeAll { $0 == key }
            pending.removeValue(forKey: key)?.task.cancel()
            prefetchTasks.removeValue(forKey: key)?.task.cancel()
            applicationPrefetch.remove(key)
        }
        applicationFingerprints = next
    }

    /// Keep finished icons, but stop work the user no longer needs right now.
    func suspendApplicationWarmup() {
        applicationWarmup?.cancel()
        applicationWarmup = nil
        applicationWarmupGeneration = UUID()
    }

    @discardableResult func prefetchFiles(_ hits: [AskFileHit]) -> [Task<Void, Never>] {
        // File mode can show more rows than mixed search; include the first folders.
        let folders = Array(hits.filter(\.isFolder).prefix(3))
        let candidates = Array(hits.prefix(12)) + folders
        let ordered = candidates.map { Key(.init(kind: .file, value: $0.path), revision: $0.modified) }
        let folderKeys = Set(folders.map { Key(.init(kind: .file, value: $0.path), revision: $0.modified) })
        var seen: Set<Key> = []
        return updatePrefetch(ordered.filter { seen.insert($0).inserted }, privateFiles: true, folders: folderKeys)
    }

    private func updatePrefetch(_ ordered: [Key], privateFiles: Bool, folders: Set<Key> = []) -> [Task<Void, Never>] {
        guard !Task.isCancelled else { return [] }
        let currentGeneration = generation, currentFileGeneration = fileGeneration
        let original = decode == nil ? worker.authorization() : nil
        guard !Task.isCancelled, generation == currentGeneration,
              !privateFiles || fileGeneration == currentFileGeneration else { return [] }
        let wanted = Set(ordered)
        let previous = privateFiles ? filePrefetch : applicationPrefetch
        for key in previous.subtracting(wanted) {
            prefetchTasks[key]?.task.cancel(); prefetchTasks[key] = nil
        }
        if privateFiles { filePrefetch = wanted } else { applicationPrefetch = wanted }
        var handles: [Task<Void, Never>] = [], observed: Set<UUID> = []
        func collect(_ entry: (id: UUID, task: Task<Void, Never>)?) {
            guard let entry, observed.insert(entry.id).inserted else { return }
            handles.append(entry.task)
        }
        // A synchronous lookup can clear the dictionary; retain already observed work for collection.
        for key in ordered { collect(prefetchTasks[key]) }
        for key in ordered {
            guard !Task.isCancelled, generation == currentGeneration,
                  !privateFiles || fileGeneration == currentFileGeneration,
                  (privateFiles ? filePrefetch : applicationPrefetch) == wanted else { break }
            let immediate = immediate(key.icon, revision: key.revision, folder: folders.contains(key))
            collect(prefetchTasks[key])
            guard !Task.isCancelled, generation == currentGeneration,
                  !privateFiles || fileGeneration == currentFileGeneration,
                  (privateFiles ? filePrefetch : applicationPrefetch) == wanted else { break }
            guard immediate == nil, prefetchTasks[key] == nil else { continue }
            let id = UUID()
            let task = Task { [weak self] in
                _ = try? await self?.load(key.icon, revision: key.revision, authorization: original)
                if self?.prefetchTasks[key]?.id == id { self?.prefetchTasks[key] = nil }
            }
            prefetchTasks[key] = (id, task); collect(prefetchTasks[key])
        }
        return handles
    }

    @discardableResult func cancelPrefetch() -> [Task<Void, Never>] {
        let tasks = prefetchTasks.values.map(\.task)
        tasks.forEach { $0.cancel() }
        prefetchTasks.removeAll()
        applicationPrefetch.removeAll(); filePrefetch.removeAll()
        return tasks
    }

    func clearFiles() {
        fileGeneration = UUID()
        for key in filePrefetch { prefetchTasks[key]?.task.cancel(); prefetchTasks[key] = nil }
        filePrefetch.removeAll()
        for (key, value) in Array(pending) where key.isPrivate {
            value.task.cancel(); pending[key] = nil
        }
        for key in fileOrder { entries[key] = nil }
        fileOrder.removeAll()
    }

    func clear() {
        generation = UUID()
        suspendApplicationWarmup()
        diskPreload?.cancel(); diskPreload = nil; diskPreloadKeys.removeAll()
        applicationWarmupKeys.removeAll()
        applicationFingerprints.removeAll()
        cancelPrefetch()
        pending.values.forEach { $0.task.cancel() }
        pending.removeAll(); entries.removeAll()
        applicationOrder.removeAll(); fileOrder.removeAll()
    }

    private func release(_ key: Key, client: UUID) {
        guard var current = pending[key], current.clients.remove(client) != nil else { return }
        if current.clients.isEmpty { pending[key] = nil; current.task.cancel() }
        else { pending[key] = current }
    }

    private func remember(_ result: AskFilePreviewPDF.Result, for key: Key) {
        entries[key] = Entry(result: result, expires: key.isPrivate ? Date().addingTimeInterval(lifetime) : nil)
        if let revision = revisions[key]?.value {
            DispatchQueue.main.async { [weak revision] in revision?.advance() }
        }
        if key.isPrivate {
            fileOrder.removeAll { $0 == key }; fileOrder.append(key)
            while fileOrder.count > fileCapacity { entries[fileOrder.removeFirst()] = nil }
        } else {
            applicationOrder.removeAll { $0 == key }; applicationOrder.append(key)
            while applicationOrder.count > capacity { entries[applicationOrder.removeFirst()] = nil }
        }
    }
}

private struct AskLauncherIconCacheKey: EnvironmentKey {
    static let defaultValue: AskLauncherIconCache? = nil
}

extension EnvironmentValues {
    var askLauncherIconCache: AskLauncherIconCache? {
        get { self[AskLauncherIconCacheKey.self] }
        set { self[AskLauncherIconCacheKey.self] = newValue }
    }
}
