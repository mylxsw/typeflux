import Foundation
import TypefluxInferenceProtocol

protocol LocalSherpaOnnxTranscribing: AnyObject {
    func prepare() async throws
    func transcribe(audioFile: AudioFile) async throws -> String
    func stop()
    var isAvailableForReuse: Bool { get }
}

extension LocalSherpaOnnxTranscribing {
    func prepare() async throws {}
    func stop() {}
    var isAvailableForReuse: Bool { true }
}

/// Out-of-process resident sherpa-onnx recognizer hosted inside TypefluxInferenceHelper.
/// Reuses WhisperWorkerClient / WhisperWorkerPool so ONNX Runtime runs in an isolated
/// helper process and stays resident between dictation requests.
final class SherpaOnnxCAPITranscriber: LocalSherpaOnnxTranscribing, @unchecked Sendable {
    static let errorDomain = "SherpaOnnxCAPITranscriber"
    static let noSpeechErrorCode = 8

    private let model: LocalSTTModel
    private let modelFolder: String
    private let threadCount: Int
    private let owner: WhisperWorkerOwner
    private let handle: ModuleHandle<WhisperWorkerClient>

    init(
        model: LocalSTTModel,
        modelFolder: String,
        threadCount: Int = SherpaOnnxCommandLineDecoder.recommendedThreadCount(),
        pool: WhisperWorkerPool = .shared,
        factory: @escaping @Sendable (InferenceConfiguration, WhisperWorkerPool) throws -> WhisperWorkerClient = {
            try WhisperWorkerClient(configuration: $0, pool: $1)
        }
    ) {
        self.model = model
        self.modelFolder = modelFolder
        self.threadCount = max(1, threadCount)

        let owner = WhisperWorkerOwner()
        self.owner = owner

        let capturedModel = model
        let capturedFolder = modelFolder
        let capturedThreads = max(1, threadCount)
        handle = ModuleHandle(
            policy: ModulePolicy(
                startupTimeout: 120,
                operationTimeout: 300,
                cleanupTimeout: 2,
                maxInFlight: 4,
                automaticallyRecover: false
            ),
            factory: {
                let configuration = try Self.makeConfiguration(
                    model: capturedModel,
                    modelFolder: capturedFolder,
                    threadCount: capturedThreads
                )
                let client = try factory(configuration, pool)
                try owner.install(client)
                var request = InferenceMessage(kind: .prepare)
                request.configuration = configuration
                _ = try await client.request(request)
                return client
            },
            cleanup: { $0.stop() },
            classify: { error in
                error as? InferenceFailure == .busy ? .operationOnly : .recover
            }
        )
    }

    deinit {
        owner.stop()
    }

    var isAvailableForReuse: Bool {
        guard owner.canReuse else { return false }
        switch handle.health.current?.state {
        case .degraded, .recovering, .circuitOpen, .disabled:
            return false
        default:
            return true
        }
    }

    func prepare() async throws {
        do {
            try await handle.perform { client in
                guard client.canReuse else { throw InferenceFailure.unavailable }
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Self.makeError(code: 5, message: "Sherpa-ONNX helper preparation failed: \(error.localizedDescription)")
        }
    }

    func transcribe(audioFile: AudioFile) async throws -> String {
        let wavURL = try AudioFileTranscoder.wavFileURL(for: audioFile)
        let owner = self.owner
        let rawText: String
        do {
            rawText = try await handle.perform { client in
                try await client.transcribe(
                    audio: wavURL,
                    lowEnergy: false,
                    prompt: nil,
                    language: nil,
                    deliverFinal: { _ in
                        try Task.checkCancellation()
                        guard owner.permitsWork else { throw CancellationError() }
                    },
                    onUpdate: { _ in }
                )
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Self.makeError(code: 4, message: "Sherpa-ONNX helper decode failed: \(error.localizedDescription)")
        }

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw Self.makeError(code: Self.noSpeechErrorCode, message: L("workflow.transcription.noSpeech"))
        }
        return trimmed
    }

    func stop() {
        handle.preventNewWork()
        owner.stop()
    }

    // MARK: - Private

    static func makeConfiguration(
        model: LocalSTTModel,
        modelFolder: String,
        threadCount: Int
    ) throws -> InferenceConfiguration {
        guard let kind = modelKind(for: model),
              let layout = SherpaOnnxModelLayout.layout(for: model) else {
            throw makeError(code: 1, message: "Unsupported sherpa-onnx model: \(model.rawValue)")
        }

        let storageURL = URL(fileURLWithPath: modelFolder, isDirectory: true)
        guard layout.isInstalled(storageURL: storageURL) else {
            throw makeError(code: 2, message: "Sherpa-ONNX model assets missing at \(storageURL.path)")
        }

        let cAPILibraryURL = layout.runtimeLibraryURL(storageURL: storageURL)
            .appendingPathComponent("libsherpa-onnx-c-api.dylib")
        guard FileManager.default.fileExists(atPath: cAPILibraryURL.path) else {
            throw makeError(code: 3, message: "libsherpa-onnx-c-api.dylib not found at \(cAPILibraryURL.path)")
        }

        let modelDirectoryURL = layout.modelDirectoryURL(storageURL: storageURL)
        return InferenceConfiguration(
            model: model.defaultModelIdentifier,
            modelFolder: storageURL.path,
            sherpaOnnx: SherpaOnnxInferenceConfiguration(
                kind: kind,
                libraryPath: cAPILibraryURL.path,
                modelDirectory: modelDirectoryURL.path,
                threadCount: max(1, threadCount)
            )
        )
    }

    private static func modelKind(for model: LocalSTTModel) -> SherpaOnnxInferenceConfiguration.ModelKind? {
        switch model {
        case .senseVoiceSmall:
            .senseVoiceSmall
        case .qwen3ASR:
            .qwen3ASR
        case .funASR:
            .funASR
        case .whisperLocal, .whisperLocalLarge:
            nil
        }
    }

    private static func makeError(code: Int, message: String) -> NSError {
        NSError(
            domain: errorDomain,
            code: code,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
