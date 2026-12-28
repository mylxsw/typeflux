import AppKit
import Foundation
import Testing
@testable import Typeflux

/// Scripted services for the feedback window: results and failures are set per test.
final class FeedbackServicesStub: FeedbackServicing, @unchecked Sendable {
    struct Submission: Equatable {
        let content: String
        let contact: String?
        let attachments: [FeedbackAttachmentPayload]
    }

    private let lock = NSLock()
    private var _submissions: [Submission] = []
    private var _uploads: [String] = []
    var credentialValue: TypefluxCloudSessionCredential?
    var imageBytes = 1000
    var videoError: Error?
    var uploadError: Error?
    var submitError: Error?
    var holdUpload = false
    var submitDelayNanoseconds: UInt64 = 0

    var submissions: [Submission] {
        lock.withLock { _submissions }
    }

    var uploads: [String] {
        lock.withLock { _uploads }
    }

    func credential() async -> TypefluxCloudSessionCredential? {
        credentialValue
    }

    func prepareImage(data _: Data, filename: String) async throws -> PreparedFeedbackFile {
        PreparedFeedbackFile(
            data: Data(count: imageBytes),
            filename: (filename as NSString).deletingPathExtension + ".jpg",
            contentType: "image/jpeg", kind: .image, thumbnail: NSImage(size: NSSize(width: 40, height: 30))
        )
    }

    func prepareVideo(url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> PreparedFeedbackFile {
        progress(0.5)
        if let videoError {
            throw videoError
        }
        return PreparedFeedbackFile(
            data: Data(count: 2000), filename: url.deletingPathExtension().lastPathComponent + ".mp4",
            contentType: "video/mp4", kind: .video, thumbnail: nil, durationSeconds: 12
        )
    }

    func upload(_ file: PreparedFeedbackFile, credential _: TypefluxCloudSessionCredential?) async throws -> String {
        if holdUpload {
            try await Task.sleep(nanoseconds: 60_000_000_000)
        }
        if let uploadError {
            throw uploadError
        }
        lock.withLock { _uploads.append(file.filename) }
        return "https://cdn.example/\(file.filename)"
    }

    func submit(
        content: String, contact: String?, attachments: [FeedbackAttachmentPayload],
        credential _: TypefluxCloudSessionCredential?
    ) async throws {
        if submitDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: submitDelayNanoseconds)
        }
        if let submitError {
            throw submitError
        }
        lock.withLock { _submissions.append(Submission(content: content, contact: contact, attachments: attachments)) }
    }
}

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct FeedbackWindowModelTests {
    private struct Fixture {
        let model: FeedbackWindowModel
        let services: FeedbackServicesStub
        let directory: URL
    }

    private func makeFixture(email: String = "me@example.com") throws -> Fixture {
        let services = FeedbackServicesStub()
        let model = FeedbackWindowModel(services: services, defaultContact: { email })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return Fixture(model: model, services: services, directory: directory)
    }

    private func file(_ name: String, bytes: Int, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(count: bytes).write(to: url)
        return url
    }

    private func settle(_: FeedbackWindowModel, until done: @MainActor () -> Bool) async throws {
        for _ in 0 ..< 400 where !done() {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(done())
    }

    @Test func `videos report progress and keep their duration`() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try fixture.model.addFiles([file("rec.mov", bytes: 10, in: fixture.directory)])
        try await settle(fixture.model) { fixture.model.attachments.first?.state.isReady == true }
        let video = try #require(fixture.model.attachments.first)
        #expect(video.kind == .video && video.contentType == "video/mp4" && video.durationSeconds == 12)
        #expect(video.filename == "rec.mp4")
    }

    @Test func `text files are uploaded unchanged and oversized ones are refused`() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let small = try file("app.log", bytes: 100, in: fixture.directory)
        let big = try file("huge.log", bytes: 5 * 1024 * 1024 + 1, in: fixture.directory)
        let zip = try file("a.zip", bytes: 10, in: fixture.directory)

        fixture.model.addFiles([small])
        try await settle(fixture.model) { fixture.model.attachments.first?.state.isReady == true }
        #expect(fixture.model.attachments[0].contentType == "text/plain")

        fixture.model.addFiles([big])
        #expect(fixture.model.attachments.count == 1)
        #expect(fixture.model.notice?.contains("huge.log") == true)
        fixture.model.addFiles([zip])
        #expect(fixture.model.attachments.count == 1)
        #expect(fixture.model.notice?.contains("a.zip") == true)
    }

    @Test func `an oversized compressed image is rejected`() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        fixture.services.imageBytes = 4 * 1024 * 1024
        fixture.model.addImageData(Data([1]), filename: "big.png")
        try await settle(fixture.model) {
            if case .rejected = fixture.model.attachments.first?.state {
                true
            } else {
                false
            }
        }
        #expect(fixture.services.uploads.isEmpty)
    }

    @Test func `a failed upload can be retried`() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        fixture.services.uploadError = FeedbackAPIError.networkError("offline")
        try fixture.model.addFiles([file("a.log", bytes: 10, in: fixture.directory)])
        try await settle(fixture.model) {
            if case .failed = fixture.model.attachments.first?.state {
                true
            } else {
                false
            }
        }
        #expect(fixture.model.statusLine.contains("a.log"))
        #expect(fixture.model.isStatusLineWarning)
        #expect(!fixture.model.canSubmit)

        fixture.services.uploadError = nil
        fixture.model.retry(id: fixture.model.attachments[0].id)
        try await settle(fixture.model) { fixture.model.attachments.first?.state.isReady == true }
    }

    @Test func `no more than six attachments`() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let urls = try (0 ..< 8).map { try file("f\($0).txt", bytes: 5, in: fixture.directory) }
        fixture.model.addFiles(urls)
        #expect(fixture.model.attachments.count == 6)
        #expect(!fixture.model.canAddAttachments)
        #expect(fixture.model.attachmentCountText == "6/6")
        #expect(fixture.model.notice == FeedbackAttachmentRejection.tooMany(limit: 6).message)
        fixture.model.addImageData(Data([1]), filename: "x.png")
        #expect(fixture.model.attachments.count == 6)
        try await settle(fixture.model) { fixture.model.attachments.allSatisfy(\.state.isReady) }
    }
}
