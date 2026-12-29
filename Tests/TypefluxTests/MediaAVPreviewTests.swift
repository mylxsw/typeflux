import AVFoundation
import XCTest
import TypefluxMediaProtocol
import TypefluxMediaRuntime
@testable import Typeflux

final class MediaAVPreviewTests: XCTestCase {
    private func request(video: Bool = false, start: Double = 0) -> MediaRequest {
        var request = MediaRequest(operation: video ? .previewVideo : .previewAudio)
        request.preview = .init(width: 100, height: 80, start: start)
        return request
    }
    private func audioResult(start: Double = 0) -> MediaPreviewResult {
        var result = MediaPreviewResult(rasters: [])
        result.duration = 31; result.start = start; result.waveform = Array(repeating: 0, count: 80)
        return result
    }

    func testTimingAndWaveformProtocolRejectsNonfiniteWrongIdentityAndMixedPayloads() throws {
        let request = request(start: 30)
        try audioResult(start: 30).validate(for: request)
        let mutations: [(inout MediaPreviewResult) -> Void] = [
            { $0.duration = nil }, { $0.duration = .infinity }, { $0.duration = -1 },
            { $0.duration = MediaAVLimits.maximumDuration + 1 }, { $0.start = .nan }, { $0.start = 29 },
            { $0.pages = 1 }, { $0.waveform = nil }, { $0.waveform = [0] },
            { $0.waveform?[0] = .infinity }, { $0.waveform?[0] = -0.1 }, { $0.waveform?[0] = 1.1 },
            { $0.rasters = [.init(width: 1, height: 1)] }
        ]
        for mutate in mutations {
            var result = audioResult(start: 30); mutate(&result)
            XCTAssertThrowsError(try result.validate(for: request))
        }
        var video = audioResult(start: 30); video.waveform = nil; video.rasters = [.init(width: 10, height: 10)]
        try video.validate(for: self.request(video: true, start: 30))
        video.waveform = []
        XCTAssertThrowsError(try video.validate(for: self.request(video: true, start: 30)))
        var wrong = request; wrong.preview?.start = .nan
        XCTAssertThrowsError(try wrong.validate())
        wrong = request; wrong.preview?.page = 1
        XCTAssertThrowsError(try wrong.validate())
        wrong = request; wrong.preview?.passage = "private"
        XCTAssertThrowsError(try wrong.validate())
        var response = MediaResponse(id: UUID()); response.preview = audioResult(start: 30)
        XCTAssertThrowsError(try response.validate(for: request))
        let encoded = try JSONEncoder().encode(request)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var options = try XCTUnwrap(object["preview"] as? [String: Any])
        options["container"] = "../../outside"
        object["preview"] = options
        XCTAssertThrowsError(try JSONDecoder().decode(MediaRequest.self, from: JSONSerialization.data(withJSONObject: object)))
        XCTAssertEqual(MediaAVLimits.start(.nan, duration: 31), 0)
        XCTAssertEqual(MediaAVLimits.start(-10, duration: 31), 0)
        XCTAssertEqual(MediaAVLimits.start(100, duration: 31), 30.999)
        XCTAssertEqual(MediaAVLimits.start(1, duration: 0), 0)
    }

    func testWaveformBoundsPrerollWindowSilenceAndNonfiniteSamples() throws {
        var accumulator = MediaWaveformAccumulator(start: 10, window: 30)
        try accumulator.admit(bytes: 0)
        XCTAssertEqual(accumulator.normalized, Array(repeating: 0, count: 80))
        try accumulator.append([100], time: 9)
        try accumulator.append([100], time: 40)
        try accumulator.append([.nan, .infinity, -0.5], time: 10)
        try accumulator.append([0.25], time: 25)
        XCTAssertEqual(accumulator.normalized[0], 1)
        XCTAssertEqual(accumulator.normalized[40], 0.5)
        XCTAssertThrowsError(try accumulator.append([], time: .nan))
        for count in [-1, 1, MediaAVLimits.chunkBytes + 4, Int.max] {
            XCTAssertThrowsError(try accumulator.admit(bytes: count))
        }
        for _ in 0 ..< MediaAVLimits.decodedBytes / MediaAVLimits.chunkBytes {
            try accumulator.admit(bytes: MediaAVLimits.chunkBytes)
        }
        XCTAssertThrowsError(try accumulator.admit(bytes: 4))
    }

    private func directory() throws -> URL { try AskAttachmentFixture.directory() }
    private func wave(_ url: URL) throws {
        let samples = Array(repeating: Float(0), count: 30 * 16000) + Array(repeating: Float(0.5), count: 16000)
        try samples.withUnsafeBytes { try SemanticMediaExtractor.wave(Data($0), to: url) }
    }
    func testMalformedOversizedAndCancelledNativeRequestsFail() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("input"); try Data("broken media".utf8).write(to: input)
        for video in [false, true] {
            do { _ = try await MediaAVDecoder.decode(request(video: video), directory: root); XCTFail("Malformed media") } catch {}
        }
        do { _ = try await MediaAVDecoder.decode(MediaRequest(operation: .image), directory: root); XCTFail("Wrong operation") } catch {}
        let file = try FileHandle(forWritingTo: input)
        try file.truncate(atOffset: UInt64(MediaAVLimits.inputBytes + 1)); try file.close()
        do { _ = try await MediaAVDecoder.decode(request(), directory: root); XCTFail("Oversize") }
        catch { XCTAssertEqual(error as? MediaFailure, .tooLarge) }
        try wave(input)
        let task = Task { try await MediaAVDecoder.decode(self.request(), directory: root) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled") } catch {}
    }

    private func instrumentedWorker() throws -> MediaWorker {
        let profiles = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/av-preview-validation")
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)
        return MediaWorker(run: { process, cancelled in
            var process = process
            process.environment["LLVM_PROFILE_FILE"] = profiles.appendingPathComponent("helper-%p.profraw").path
            return try ManagedProcess().runBlocking(process, isCancelled: cancelled)
        })
    }
    func testSeparateInputLimitsAndLateResultRejection() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("sparse")
        FileManager.default.createFile(atPath: input.path, contents: nil)
        let file = try FileHandle(forWritingTo: input); defer { try? file.close() }
        try file.truncate(atOffset: UInt64(MediaLimits.inputBytes + 1))
        let state = AVPreviewState()
        let worker = MediaWorker(run: { process, _ in
            state.calls += 1
            let request = try JSONDecoder().decode(MediaRequest.self, from: XCTUnwrap(process.stdin))
            var response = MediaResponse(id: request.id); response.preview = self.audioResult()
            return .init(termination: .exited(0), exitCode: 0,
                stdout: String(decoding: try JSONEncoder().encode(response), as: UTF8.self), stderr: "", outputTruncated: false)
        })
        _ = try worker.perform(.previewAudio, input: .file(input), preview: request().preview, isCancelled: { false }) { _, _ in () }
        XCTAssertEqual(state.calls, 1)
        XCTAssertThrowsError(try worker.decode(.image, input: .file(input)))
        try file.truncate(atOffset: UInt64(MediaAVLimits.inputBytes + 1))
        XCTAssertThrowsError(try worker.perform(.previewAudio, input: .file(input), preview: request().preview,
                                               isCancelled: { false }) { _, _ in () })
        XCTAssertEqual(state.calls, 1)
        try file.truncate(atOffset: 1)
        XCTAssertThrowsError(try worker.perform(.previewAudio, input: .file(input), preview: request().preview,
                                               isCancelled: { state.cancelled }) { _, _ in state.cancelled = true })
        XCTAssertEqual(state.calls, 2); XCTAssertEqual(worker.activeCount, 0)
    }
}
private final class AVPreviewState: @unchecked Sendable { var calls = 0; var cancelled = false }
