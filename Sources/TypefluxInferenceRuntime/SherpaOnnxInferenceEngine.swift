import Foundation
import TypefluxInferenceProtocol
import TypefluxSherpaCAPI

/// Resident sherpa-onnx C API engine hosted inside TypefluxInferenceHelper.
/// Dynamically loads libsherpa-onnx-c-api.dylib via TypefluxSherpaCAPI and keeps
/// the recognizer alive across dictation requests until the helper exits.
public final class SherpaOnnxInferenceEngine: InferenceEngine, @unchecked Sendable {
    private var library: OpaquePointer?
    private var recognizer: OpaquePointer?

    public init() {}

    deinit {
        destroyResources()
    }

    public func prepare(_ configuration: InferenceConfiguration) async throws -> String? {
        try configuration.validate()
        guard let sherpaConfig = configuration.sherpaOnnx else {
            throw InferenceFailure.protocolViolation
        }
        guard FileManager.default.fileExists(atPath: sherpaConfig.libraryPath),
              FileManager.default.fileExists(atPath: sherpaConfig.modelDirectory) else {
            throw InferenceFailure.unavailable
        }

        destroyResources()

        var errorBuffer = [CChar](repeating: 0, count: 512)
        guard let openedLibrary = sherpaConfig.libraryPath.withCString({ path in
            tf_sherpa_library_open(path, &errorBuffer, Int32(errorBuffer.count))
        }) else {
            throw InferenceFailure.engineFailed
        }

        do {
            let created = try createRecognizer(library: openedLibrary, config: sherpaConfig)
            library = openedLibrary
            recognizer = created
            return configuration.modelFolder ?? sherpaConfig.modelDirectory
        } catch {
            tf_sherpa_library_close(openedLibrary)
            throw error
        }
    }

    public func transcribe(
        _ request: InferenceMessage,
        progress _: @escaping @Sendable (String) -> Bool
    ) async throws -> String {
        guard let recognizer, let audioPath = request.audioPath else {
            throw InferenceFailure.unavailable
        }

        var errorBuffer = [CChar](repeating: 0, count: 512)
        guard let jsonPtr = audioPath.withCString({ path in
            tf_sherpa_recognizer_decode_wav(recognizer, path, &errorBuffer, Int32(errorBuffer.count))
        }) else {
            throw InferenceFailure.engineFailed
        }
        defer { tf_sherpa_string_free(jsonPtr) }

        let jsonLine = String(cString: jsonPtr).trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.extractTranscript(fromJSONLine: jsonLine)
    }

    // MARK: - Private

    private func createRecognizer(
        library: OpaquePointer,
        config sherpaConfig: SherpaOnnxInferenceConfiguration
    ) throws -> OpaquePointer {
        let modelDirectory = URL(fileURLWithPath: sherpaConfig.modelDirectory, isDirectory: true)
        var cConfig = TFSherpaOfflineRecognizerConfig()
        cConfig.feat_config.sample_rate = 16000
        cConfig.feat_config.feature_dim = 80
        cConfig.model_config.num_threads = Int32(max(1, sherpaConfig.threadCount))
        cConfig.model_config.debug = 0

        var cStrings: [UnsafeMutablePointer<CChar>] = []
        defer {
            for ptr in cStrings {
                free(ptr)
            }
        }

        func intern(_ value: String) -> UnsafePointer<CChar> {
            let duplicated = strdup(value)!
            cStrings.append(duplicated)
            return UnsafePointer(duplicated)
        }

        cConfig.model_config.provider = intern("cpu")
        cConfig.decoding_method = intern("greedy_search")

        switch sherpaConfig.kind {
        case .senseVoiceSmall:
            cConfig.model_config.tokens = intern(modelDirectory.appendingPathComponent("tokens.txt").path)
            cConfig.model_config.sense_voice.model = intern(modelDirectory.appendingPathComponent("model.int8.onnx").path)
            cConfig.model_config.sense_voice.language = intern("auto")
            cConfig.model_config.sense_voice.use_itn = 1

        case .qwen3ASR:
            cConfig.model_config.qwen3_asr.conv_frontend = intern(
                modelDirectory.appendingPathComponent("conv_frontend.onnx").path
            )
            cConfig.model_config.qwen3_asr.encoder = intern(
                modelDirectory.appendingPathComponent("encoder.int8.onnx").path
            )
            cConfig.model_config.qwen3_asr.decoder = intern(
                modelDirectory.appendingPathComponent("decoder.int8.onnx").path
            )
            cConfig.model_config.qwen3_asr.tokenizer = intern(
                modelDirectory.appendingPathComponent("tokenizer").path
            )
            cConfig.model_config.qwen3_asr.max_total_len = 1500
            cConfig.model_config.qwen3_asr.max_new_tokens = 512
            cConfig.model_config.qwen3_asr.temperature = 0
            cConfig.model_config.qwen3_asr.top_p = 0.8
            cConfig.model_config.qwen3_asr.seed = 42

        case .funASR:
            cConfig.model_config.tokens = intern(modelDirectory.appendingPathComponent("tokens.txt").path)
            cConfig.model_config.paraformer.model = intern(modelDirectory.appendingPathComponent("model.int8.onnx").path)
        }

        var errorBuffer = [CChar](repeating: 0, count: 512)
        guard let created = tf_sherpa_recognizer_create(library, &cConfig, &errorBuffer, Int32(errorBuffer.count)) else {
            throw InferenceFailure.engineFailed
        }
        return created
    }

    private func destroyResources() {
        if let recognizer {
            tf_sherpa_recognizer_destroy(recognizer)
            self.recognizer = nil
        }
        if let library {
            tf_sherpa_library_close(library)
            self.library = nil
        }
    }

    static func extractTranscript(fromJSONLine line: String) -> String {
        guard !line.isEmpty else { return "" }
        if line.first == "{",
           let data = line.data(using: .utf8),
           let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = payload["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return line
    }
}

/// Selects the WhisperKit or Sherpa-ONNX inference engine on prepare() so a
/// single TypefluxInferenceHelper binary can host either local runtime.
public final class RoutingInferenceEngine: InferenceEngine, @unchecked Sendable {
    private var activeEngine: (any InferenceEngine)?

    public init() {}

    public func prepare(_ configuration: InferenceConfiguration) async throws -> String? {
        try configuration.validate()
        let engine: any InferenceEngine = configuration.sherpaOnnx != nil
            ? SherpaOnnxInferenceEngine()
            : WhisperInferenceEngine()
        let modelPath = try await engine.prepare(configuration)
        activeEngine = engine
        return modelPath
    }

    public func transcribe(
        _ request: InferenceMessage,
        progress: @escaping @Sendable (String) -> Bool
    ) async throws -> String {
        guard let activeEngine else { throw InferenceFailure.unavailable }
        return try await activeEngine.transcribe(request, progress: progress)
    }
}
