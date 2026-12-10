@testable import Typeflux
import TypefluxInferenceProtocol
import TypefluxInferenceRuntime
import XCTest

final class SherpaOnnxCAPITranscriberTests: XCTestCase {
    func testRecommendedThreadCountClampsBetweenOneAndFour() {
        XCTAssertEqual(SherpaOnnxCommandLineDecoder.recommendedThreadCount(processorCount: 0), 1)
        XCTAssertEqual(SherpaOnnxCommandLineDecoder.recommendedThreadCount(processorCount: 1), 1)
        XCTAssertEqual(SherpaOnnxCommandLineDecoder.recommendedThreadCount(processorCount: 2), 2)
        XCTAssertEqual(SherpaOnnxCommandLineDecoder.recommendedThreadCount(processorCount: 4), 4)
        XCTAssertEqual(SherpaOnnxCommandLineDecoder.recommendedThreadCount(processorCount: 12), 4)
    }

    func testCommandLineDecoderIncludesNumThreadsForAllSherpaModels() throws {
        let storageURL = URL(fileURLWithPath: "/tmp/sherpa-test", isDirectory: true)
        let audioURL = URL(fileURLWithPath: "/tmp/sample.wav")

        for model in [LocalSTTModel.senseVoiceSmall, .qwen3ASR, .funASR] {
            let layout = try XCTUnwrap(SherpaOnnxModelLayout.layout(for: model))
            let decoder = SherpaOnnxCommandLineDecoder(
                model: model,
                modelIdentifier: model.defaultModelIdentifier,
                modelFolder: storageURL.path,
                threadCount: 4
            )
            let args = try decoder.commandLineArguments(
                layout: layout,
                storageURL: storageURL,
                audioURL: audioURL
            )
            XCTAssertTrue(
                args.contains("--num-threads=4"),
                "Expected --num-threads=4 for \(model.rawValue), got: \(args)"
            )
        }
    }

    func testSherpaOnnxInferenceConfigurationValidationAndCodableRoundTrip() throws {
        let valid = InferenceConfiguration(
            model: "sensevoice-small",
            modelFolder: "/tmp/model",
            sherpaOnnx: SherpaOnnxInferenceConfiguration(
                kind: .senseVoiceSmall,
                libraryPath: "/tmp/lib/libsherpa-onnx-c-api.dylib",
                modelDirectory: "/tmp/model/sensevoice",
                threadCount: 4
            )
        )
        XCTAssertNoThrow(try valid.validate())

        let encoded = try JSONEncoder().encode(valid)
        let decoded = try JSONDecoder().decode(InferenceConfiguration.self, from: encoded)
        XCTAssertEqual(decoded, valid)

        let relativeLibrary = InferenceConfiguration(
            model: "sensevoice-small",
            sherpaOnnx: SherpaOnnxInferenceConfiguration(
                kind: .senseVoiceSmall,
                libraryPath: "relative/libsherpa-onnx-c-api.dylib",
                modelDirectory: "/tmp/model/sensevoice",
                threadCount: 4
            )
        )
        XCTAssertThrowsError(try relativeLibrary.validate())

        let zeroThreads = InferenceConfiguration(
            model: "sensevoice-small",
            sherpaOnnx: SherpaOnnxInferenceConfiguration(
                kind: .senseVoiceSmall,
                libraryPath: "/tmp/lib/libsherpa-onnx-c-api.dylib",
                modelDirectory: "/tmp/model/sensevoice",
                threadCount: 0
            )
        )
        XCTAssertThrowsError(try zeroThreads.validate())
    }

    func testRoutingInferenceEngineFailsCleanlyWhenSherpaAssetsMissing() async {
        let engine = RoutingInferenceEngine()
        let config = InferenceConfiguration(
            model: "sensevoice-small",
            modelFolder: "/nonexistent/storage",
            sherpaOnnx: SherpaOnnxInferenceConfiguration(
                kind: .senseVoiceSmall,
                libraryPath: "/nonexistent/libsherpa-onnx-c-api.dylib",
                modelDirectory: "/nonexistent/model",
                threadCount: 4
            )
        )
        do {
            _ = try await engine.prepare(config)
            XCTFail("Expected prepare() to throw when sherpa-onnx assets are missing")
        } catch let error as InferenceFailure {
            XCTAssertEqual(error, .unavailable)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testLocalModelTranscriberReusesResidentSherpaRecognizerAndEvictsOnSwitch() async throws {
        let suite = "SherpaCache-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = SettingsStore(defaults: defaults)
        settings.localSTTModel = .senseVoiceSmall
        settings.localSTTAutoSetup = false

        let manager = StubLocalSTTModelManager(
            preparedInfo: .init(storagePath: "/fixture", sourceDisplayName: "fixture")
        )
        let sherpaFactory = StubSherpaOnnxTranscriberFactory()
        let whisperFactory = StubWhisperTranscriberFactory()
        let transcriber = LocalModelTranscriber(
            settingsStore: settings,
            modelManager: manager,
            whisperKitTranscriberFactory: whisperFactory.make(modelName:modelFolder:),
            sherpaOnnxTranscriberFactory: sherpaFactory.make(model:modelFolder:)
        )

        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sherpa-capi-test-\(UUID().uuidString).wav")
        try Data("RIFF".utf8).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }
        let audioFile = AudioFile(fileURL: audioURL, duration: 1.0)

        await transcriber.prepareForRecording()
        XCTAssertEqual(sherpaFactory.created.count, 1)
        XCTAssertEqual(sherpaFactory.created[0].prepareCount, 1)

        let first = try await transcriber.transcribe(audioFile: audioFile)
        let second = try await transcriber.transcribe(audioFile: audioFile)
        XCTAssertEqual(first, "resident transcript")
        XCTAssertEqual(second, "resident transcript")
        XCTAssertEqual(sherpaFactory.created.count, 1)
        XCTAssertEqual(sherpaFactory.created[0].transcribeCount, 2)
        XCTAssertFalse(sherpaFactory.created[0].stopped)

        // Switching to another Sherpa model stops the previous resident helper.
        settings.localSTTModel = .qwen3ASR
        _ = try await transcriber.transcribe(audioFile: audioFile)
        XCTAssertEqual(sherpaFactory.created.count, 2)
        XCTAssertTrue(sherpaFactory.created[0].stopped)
        XCTAssertFalse(sherpaFactory.created[1].stopped)

        // Switching to WhisperKit stops the resident Sherpa helper.
        settings.localSTTModel = .whisperLocal
        await transcriber.prepareForRecording()
        XCTAssertTrue(sherpaFactory.created[1].stopped)
    }

    func testSherpaOnnxCAPITranscriberFailsCleanlyWhenAssetsMissing() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sherpa-missing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let transcriber = SherpaOnnxCAPITranscriber(
            model: .senseVoiceSmall,
            modelFolder: tempDir.path,
            threadCount: 4
        )
        do {
            try await transcriber.prepare()
            XCTFail("Expected prepare() to throw when assets are missing")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }
}

private final class StubLocalSTTModelManager: LocalSTTModelManaging {
    let preparedInfo: LocalSTTPreparedModelInfo?

    init(preparedInfo: LocalSTTPreparedModelInfo?) {
        self.preparedInfo = preparedInfo
    }

    func prepareModel(settingsStore _: SettingsStore, onUpdate _: (@Sendable (LocalSTTPreparationUpdate) -> Void)?) async throws {}
    func preparedModelInfo(settingsStore _: SettingsStore) -> LocalSTTPreparedModelInfo? { preparedInfo }
    func isModelAvailable(_: LocalSTTModel) -> Bool { preparedInfo != nil }
    func deleteModelFiles(_: LocalSTTModel) throws {}
    func storagePath(for _: LocalSTTConfiguration) -> String { preparedInfo?.storagePath ?? "" }
}

private final class StubSherpaOnnxTranscriber: LocalSherpaOnnxTranscribing {
    var prepareCount = 0
    var transcribeCount = 0
    var stopped = false

    var isAvailableForReuse: Bool { !stopped }

    func prepare() async throws {
        prepareCount += 1
    }

    func transcribe(audioFile _: AudioFile) async throws -> String {
        transcribeCount += 1
        return "resident transcript"
    }

    func stop() {
        stopped = true
    }
}

private final class StubSherpaOnnxTranscriberFactory {
    var created: [StubSherpaOnnxTranscriber] = []

    func make(model _: LocalSTTModel, modelFolder _: String) -> LocalSherpaOnnxTranscribing {
        let instance = StubSherpaOnnxTranscriber()
        created.append(instance)
        return instance
    }
}

private final class StubWhisperTranscriber: LocalWhisperKitTranscribing {
    func transcribeStream(
        audioFile _: AudioFile,
        profile _: TranscriptionProfile,
        prompt _: String?,
        onUpdate _: @escaping @Sendable (TranscriptionSnapshot) async -> Void
    ) async throws -> String {
        "whisper"
    }

    func prepare(onProgress _: ((Double, String) -> Void)?) async throws {}
}

private final class StubWhisperTranscriberFactory {
    func make(modelName _: String, modelFolder _: String) -> LocalWhisperKitTranscribing {
        StubWhisperTranscriber()
    }
}
