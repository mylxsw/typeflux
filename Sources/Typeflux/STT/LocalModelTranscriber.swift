import Foundation

protocol LocalWhisperKitTranscribing: AnyObject {
    func transcribeStream(
        audioFile: AudioFile,
        profile: TranscriptionProfile,
        prompt: String?,
        onUpdate: @escaping @Sendable (TranscriptionSnapshot) async -> Void
    ) async throws -> String

    func prepare(onProgress: ((Double, String) -> Void)?) async throws
    func stop()
    var isAvailableForReuse: Bool { get }
}

extension LocalWhisperKitTranscribing {
    func stop() {}
    var isAvailableForReuse: Bool { true }
}

final class LocalModelTranscriber: TranscriptionProfileAwareTranscriber {
    static let defaultWhisperKitKeepAliveDuration: TimeInterval = 30 * 60
    static let persistentWhisperKitKeepAliveDuration: TimeInterval? = nil
    static let notPreparedErrorDomain = "LocalModelTranscriber"
    static let notPreparedErrorCode = 1

    private let settingsStore: SettingsStore
    private let modelManager: LocalSTTModelManaging
    private let whisperKitTranscriberFactory: (String, String) -> LocalWhisperKitTranscribing
    private let sherpaOnnxTranscriberFactory: (LocalSTTModel, String) -> LocalSherpaOnnxTranscribing
    private let whisperKitKeepAliveDurationWhenMemoryOptimized: TimeInterval
    private let memoryOptimizationEnabledOverride: (() -> Bool)?
    private let whisperKitCacheLock = NSLock()
    /// Single active WhisperKit pipeline cache keyed by model name + resolved model folder.
    /// WhisperKit keeps CoreML graphs resident after the first load, so we drop stale
    /// entries on model switch to release memory from the previously selected model.
    private var whisperKitCache: [String: LocalWhisperKitTranscribing] = [:]
    private var whisperKitCacheExpirationTask: Task<Void, Never>?
    private let sherpaOnnxCacheLock = NSLock()
    /// Single active resident sherpa-onnx C API recognizer cache keyed by model + resolved folder.
    private var sherpaOnnxCache: [String: LocalSherpaOnnxTranscribing] = [:]
    private var sherpaOnnxCacheExpirationTask: Task<Void, Never>?

    init(
        settingsStore: SettingsStore,
        modelManager: LocalSTTModelManaging,
        whisperKitKeepAliveDuration: TimeInterval = defaultWhisperKitKeepAliveDuration,
        memoryOptimizationEnabledOverride: (() -> Bool)? = nil,
        whisperKitTranscriberFactory: @escaping (String, String)
            -> LocalWhisperKitTranscribing = { modelName, modelFolder in
                WhisperKitTranscriber(modelName: modelName, modelFolder: modelFolder)
            },
        sherpaOnnxTranscriberFactory: @escaping (LocalSTTModel, String)
            -> LocalSherpaOnnxTranscribing = { model, modelFolder in
                SherpaOnnxCAPITranscriber(model: model, modelFolder: modelFolder)
            }
    ) {
        self.settingsStore = settingsStore
        self.modelManager = modelManager
        whisperKitKeepAliveDurationWhenMemoryOptimized = whisperKitKeepAliveDuration
        self.memoryOptimizationEnabledOverride = memoryOptimizationEnabledOverride
        self.whisperKitTranscriberFactory = whisperKitTranscriberFactory
        self.sherpaOnnxTranscriberFactory = sherpaOnnxTranscriberFactory
    }

    func transcribe(audioFile: AudioFile) async throws -> String {
        try await transcribeStream(audioFile: audioFile) { _ in }
    }

    func transcribeStream(
        audioFile: AudioFile,
        onUpdate: @escaping @Sendable (TranscriptionSnapshot) async -> Void
    ) async throws -> String {
        try await transcribeStream(audioFile: audioFile, profile: .standard, onUpdate: onUpdate)
    }

    func transcribeStream(
        audioFile: AudioFile,
        profile: TranscriptionProfile,
        onUpdate: @escaping @Sendable (TranscriptionSnapshot) async -> Void
    ) async throws -> String {
        let model = selectedModelIdentifier()

        switch settingsStore.localSTTModel {
        case .whisperLocal, .whisperLocalLarge:
            removeSherpaOnnxCache(keepingCapacity: false)
            let modelInfo = try await preparedModelInfo()
            let transcriber = whisperKitTranscriber(for: model, modelFolder: modelInfo.storagePath)
            return try await transcriber.transcribeStream(
                audioFile: audioFile,
                profile: profile,
                prompt: profile == .lowEnergyRetry ? vocabularyPromptText() : nil,
                onUpdate: onUpdate
            )

        case .senseVoiceSmall, .qwen3ASR, .funASR:
            removeWhisperKitCache(keepingCapacity: false)
            let modelInfo = try await preparedModelInfo()
            return try await transcribeWithSherpaOnnx(
                model: settingsStore.localSTTModel,
                modelIdentifier: model,
                modelFolder: modelInfo.storagePath,
                audioFile: audioFile,
                onUpdate: onUpdate
            )
        }
    }

    deinit {
        whisperKitCacheExpirationTask?.cancel()
        whisperKitCache.values.forEach { $0.stop() }
        sherpaOnnxCacheExpirationTask?.cancel()
        sherpaOnnxCache.values.forEach { $0.stop() }
    }

    // MARK: - Private

    private func preparedModelInfo() async throws -> LocalSTTPreparedModelInfo {
        if let prepared = modelManager.preparedModelInfo(settingsStore: settingsStore) {
            return prepared
        }

        guard settingsStore.localSTTAutoSetup else {
            throw notPreparedError()
        }

        try await modelManager.prepareModel(settingsStore: settingsStore, onUpdate: nil)
        guard let prepared = modelManager.preparedModelInfo(settingsStore: settingsStore) else {
            throw preparedPathUnavailableError()
        }
        return prepared
    }

    private func whisperKitTranscriber(for identifier: String, modelFolder: String) -> LocalWhisperKitTranscribing {
        let modelName = identifier.hasPrefix("whisperkit-")
            ? String(identifier.dropFirst("whisperkit-".count))
            : identifier
        let cacheKey = "\(modelName)|\(modelFolder)"
        whisperKitCacheLock.lock()
        if let cached = whisperKitCache[cacheKey], cached.isAvailableForReuse {
            refreshWhisperKitCacheExpiration(for: cacheKey)
            whisperKitCacheLock.unlock()
            return cached
        }

        whisperKitCache.values.forEach { $0.stop() }
        whisperKitCache.removeAll(keepingCapacity: true)
        let transcriber = whisperKitTranscriberFactory(modelName, modelFolder)
        whisperKitCache[cacheKey] = transcriber
        refreshWhisperKitCacheExpiration(for: cacheKey)
        whisperKitCacheLock.unlock()
        return transcriber
    }

    private func removeWhisperKitCache(keepingCapacity: Bool) {
        whisperKitCacheLock.lock()
        whisperKitCacheExpirationTask?.cancel()
        whisperKitCacheExpirationTask = nil
        whisperKitCache.values.forEach { $0.stop() }
        whisperKitCache.removeAll(keepingCapacity: keepingCapacity)
        whisperKitCacheLock.unlock()
    }

    private func refreshWhisperKitCacheExpiration(for cacheKey: String) {
        whisperKitCacheExpirationTask?.cancel()
        guard let keepAliveDuration = whisperKitKeepAliveDuration else {
            whisperKitCacheExpirationTask = nil
            return
        }
        whisperKitCacheExpirationTask = Task { [weak self] in
            let nanoseconds = UInt64(max(keepAliveDuration, 0) * 1_000_000_000)
            if nanoseconds > 0 {
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
            guard !Task.isCancelled else { return }
            self?.expireWhisperKitCache(cacheKey: cacheKey)
        }
    }

    private func expireWhisperKitCache(cacheKey: String) {
        whisperKitCacheLock.lock()
        whisperKitCache.removeValue(forKey: cacheKey)?.stop()
        if whisperKitCache.isEmpty {
            whisperKitCacheExpirationTask = nil
        }
        whisperKitCacheLock.unlock()
    }

    private func transcribeWithSherpaOnnx(
        model: LocalSTTModel,
        modelIdentifier: String,
        modelFolder: String,
        audioFile: AudioFile,
        onUpdate: @escaping @Sendable (TranscriptionSnapshot) async -> Void
    ) async throws -> String {
        let resident = sherpaOnnxTranscriber(for: model, modelFolder: modelFolder)
        do {
            let text = try await resident.transcribe(audioFile: audioFile)
            await onUpdate(TranscriptionSnapshot(text: text, isFinal: true))
            return text
        } catch {
            let nsError = error as NSError
            if Task.isCancelled || (nsError.domain == SherpaOnnxCAPITranscriber.errorDomain
                && nsError.code == SherpaOnnxCAPITranscriber.noSpeechErrorCode) {
                throw error
            }
            removeSherpaOnnxCache(keepingCapacity: false)
            let fallback: Transcriber = switch model {
            case .senseVoiceSmall:
                SenseVoiceTranscriber(modelIdentifier: modelIdentifier, modelFolder: modelFolder)
            case .qwen3ASR:
                Qwen3ASRTranscriber(modelIdentifier: modelIdentifier, modelFolder: modelFolder)
            case .funASR:
                FunASRTranscriber(modelIdentifier: modelIdentifier, modelFolder: modelFolder)
            case .whisperLocal, .whisperLocalLarge:
                throw error
            }
            return try await fallback.transcribeStream(audioFile: audioFile, onUpdate: onUpdate)
        }
    }

    private func sherpaOnnxTranscriber(
        for model: LocalSTTModel,
        modelFolder: String
    ) -> LocalSherpaOnnxTranscribing {
        let cacheKey = "\(model.rawValue)|\(modelFolder)"
        sherpaOnnxCacheLock.lock()
        if let cached = sherpaOnnxCache[cacheKey], cached.isAvailableForReuse {
            refreshSherpaOnnxCacheExpiration(for: cacheKey)
            sherpaOnnxCacheLock.unlock()
            return cached
        }

        sherpaOnnxCache.values.forEach { $0.stop() }
        sherpaOnnxCache.removeAll(keepingCapacity: true)
        let transcriber = sherpaOnnxTranscriberFactory(model, modelFolder)
        sherpaOnnxCache[cacheKey] = transcriber
        refreshSherpaOnnxCacheExpiration(for: cacheKey)
        sherpaOnnxCacheLock.unlock()
        return transcriber
    }

    private func removeSherpaOnnxCache(keepingCapacity: Bool) {
        sherpaOnnxCacheLock.lock()
        sherpaOnnxCacheExpirationTask?.cancel()
        sherpaOnnxCacheExpirationTask = nil
        sherpaOnnxCache.values.forEach { $0.stop() }
        sherpaOnnxCache.removeAll(keepingCapacity: keepingCapacity)
        sherpaOnnxCacheLock.unlock()
    }

    private func refreshSherpaOnnxCacheExpiration(for cacheKey: String) {
        sherpaOnnxCacheExpirationTask?.cancel()
        guard let keepAliveDuration = whisperKitKeepAliveDuration else {
            sherpaOnnxCacheExpirationTask = nil
            return
        }
        sherpaOnnxCacheExpirationTask = Task { [weak self] in
            let nanoseconds = UInt64(max(keepAliveDuration, 0) * 1_000_000_000)
            if nanoseconds > 0 {
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
            guard !Task.isCancelled else { return }
            self?.expireSherpaOnnxCache(cacheKey: cacheKey)
        }
    }

    private func expireSherpaOnnxCache(cacheKey: String) {
        sherpaOnnxCacheLock.lock()
        sherpaOnnxCache.removeValue(forKey: cacheKey)?.stop()
        if sherpaOnnxCache.isEmpty {
            sherpaOnnxCacheExpirationTask = nil
        }
        sherpaOnnxCacheLock.unlock()
    }

    private var whisperKitKeepAliveDuration: TimeInterval? {
        (memoryOptimizationEnabledOverride?() ?? settingsStore.localSTTMemoryOptimizationEnabled)
            ? whisperKitKeepAliveDurationWhenMemoryOptimized
            : Self.persistentWhisperKitKeepAliveDuration
    }

    private func vocabularyPromptText() -> String? {
        PromptCatalog.transcriptionVocabularyHint(terms: VocabularyStore.activeTerms())
    }

    private func selectedModelIdentifier() -> String {
        let identifier = settingsStore.localSTTModelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return identifier.isEmpty ? settingsStore.localSTTModel.defaultModelIdentifier : identifier
    }

    private func notPreparedError() -> NSError {
        NSError(
            domain: Self.notPreparedErrorDomain,
            code: Self.notPreparedErrorCode,
            userInfo: [NSLocalizedDescriptionKey: L("localSTT.error.notPrepared")]
        )
    }

    private func preparedPathUnavailableError() -> NSError {
        NSError(
            domain: "LocalModelTranscriber",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: L("localSTT.error.preparedPathUnavailable")]
        )
    }
}

// MARK: - Pre-warm support

extension LocalModelTranscriber: RecordingPrewarmingTranscriber {
    /// Eagerly initialises the active local ASR runtime (WhisperKit CoreML or
    /// resident sherpa-onnx C API) so the first transcription call avoids cold load.
    func prepareForRecording() async {
        switch settingsStore.localSTTModel {
        case .whisperLocal, .whisperLocalLarge:
            removeSherpaOnnxCache(keepingCapacity: false)
            guard let modelInfo = modelManager.preparedModelInfo(settingsStore: settingsStore) else { return }
            let model = selectedModelIdentifier()
            let transcriber = whisperKitTranscriber(for: model, modelFolder: modelInfo.storagePath)
            try? await transcriber.prepare(onProgress: nil)

        case .senseVoiceSmall, .qwen3ASR, .funASR:
            removeWhisperKitCache(keepingCapacity: false)
            guard let modelInfo = modelManager.preparedModelInfo(settingsStore: settingsStore) else { return }
            let transcriber = sherpaOnnxTranscriber(
                for: settingsStore.localSTTModel,
                modelFolder: modelInfo.storagePath
            )
            try? await transcriber.prepare()
        }
    }

    func cancelPreparedRecording() async {
        // WhisperKit stays loaded in memory once initialised; nothing to cancel.
    }
}
