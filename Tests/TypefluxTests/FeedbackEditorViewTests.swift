import AppKit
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
    @Test func `a file that is not a video is refused`() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString).mov")
        try Data("not a video".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        await #expect(throws: FeedbackMediaError.videoUnreadable) {
            try await FeedbackVideoCompressor.compress(url: url) { _ in }
        }
    }
}
