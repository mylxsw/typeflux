import AppKit
import AVFoundation
import Testing
import UniformTypeIdentifiers
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct FeedbackEditorViewTests {
    private typealias UI = SettingsBehaviorTestSupport

    @Test func `screenshots are named by time`() {
        let name = FeedbackEditorView.screenshotName()
        #expect(name.range(of: #"^screenshot-\d{4}-\d{2}-\d{2}-\d{6}\.png$"#, options: .regularExpression) != nil)
    }

    @Test func `live services prepare images and report no sign-in`() async throws {
        try await UI.withFixture { _ in
            let services = LiveFeedbackServices()
            let png = AskAttachmentFixture.encode(AskAttachmentFixture.image(width: 64, height: 32), type: .png)

            let prepared = try await services.prepareImage(data: png, filename: "shot.png")
            #expect(prepared.filename == "shot.jpg" && prepared.contentType == "image/jpeg")

            let credential = await services.credential()
            #expect(credential == nil)
        }
    }
}

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct FeedbackWindowCaptureTests {
    @Test func `a screenshot is added as an image attachment`() throws {
        let model = FeedbackWindowModel(services: FeedbackServicesStub(), defaultContact: { "" })
        defer { model.reset() }
        let png = AskAttachmentFixture.encode(AskAttachmentFixture.image(width: 16, height: 16), type: .png)
        let filename = FeedbackEditorView.screenshotName()
        model.addImageData(png, filename: filename)
        let attachment = try #require(model.attachments.first)
        #expect(attachment.filename == filename && attachment.kind == .image)
        #expect(model.editor.attachmentProvider(attachment.id)?.filename == filename)
    }

    @Test func `the attachment limit prevents adding another screenshot`() {
        let model = FeedbackWindowModel(services: FeedbackServicesStub(), defaultContact: { "" })
        defer { model.reset() }
        for index in 0 ..< FeedbackAttachmentPolicy.maxAttachmentCount {
            _ = model.beginAttachment(filename: "p\(index).png", kind: .image, originalSize: 1)
        }
        #expect(!model.canAddAttachments)
        model.addImageData(Data([1]), filename: FeedbackEditorView.screenshotName())
        #expect(model.attachments.count == FeedbackAttachmentPolicy.maxAttachmentCount)
        #expect(model.notice == FeedbackAttachmentRejection.tooMany(limit: FeedbackAttachmentPolicy.maxAttachmentCount).message)
    }
}

struct FeedbackVideoCompressorTests {
    /// Writes a short H.264 clip so the compressor has a real asset to work on.
    private func makeVideo(seconds: Int) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-src-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 96
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 128, kCVPixelBufferHeightKey as String: 96
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0 ..< seconds * 10 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 128, 96, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let base = CVPixelBufferGetBaseAddress(pixels) {
                memset(base, Int32(frame * 7 % 255), CVPixelBufferGetDataSize(pixels))
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed, "the sample video must be written")
        return url
    }

    @Test func `a recording is compressed to an mp4 with its duration and a cover`() async throws {
        let source = try await makeVideo(seconds: 2)
        defer { try? FileManager.default.removeItem(at: source) }
        let progress = ProgressLog()

        let prepared = try await FeedbackVideoCompressor.compress(url: source) { progress.record($0) }

        #expect(prepared.kind == .video && prepared.contentType == "video/mp4")
        #expect(prepared.filename.hasSuffix(".mp4") && !prepared.data.isEmpty)
        #expect(Int64(prepared.data.count) <= FeedbackAttachmentPolicy.maxVideoBytes)
        #expect((prepared.durationSeconds ?? 0) > 1.5)
        #expect(prepared.thumbnail != nil)
        #expect(progress.last == 1)
    }

    @Test func `a file that is not a video is refused`() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString).mov")
        try Data("not a video".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        await #expect(throws: FeedbackMediaError.videoUnreadable) {
            try await FeedbackVideoCompressor.compress(url: url) { _ in }
        }
    }

    @Test func `a cancelled export stops`() async throws {
        let source = try await makeVideo(seconds: 2)
        defer { try? FileManager.default.removeItem(at: source) }
        let task = Task {
            try await FeedbackVideoCompressor.compress(url: source) { _ in }
        }
        task.cancel()
        await #expect(throws: (any Error).self) {
            _ = try await task.value
        }
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []

    func record(_ value: Double) {
        lock.withLock { values.append(value) }
    }

    var last: Double? {
        lock.withLock { values.last }
    }
}
