import Combine
@testable import Typeflux
import XCTest

@MainActor
final class ImageHostUploadServiceTests: XCTestCase {
    private var copied: [String] = []
    private var recorded: [ClipboardUpload] = []
    private var saved: [Data] = []
    private var secrets = InMemoryImageHostSecrets()

    override func setUp() async throws {
        copied = []
        recorded = []
        saved = []
        secrets = InMemoryImageHostSecrets()
    }

    private func makeService(_ transport: FakeImageHostTransport, hosts: [ImageHost] = [ImageHostFixtures.minio()],
                             configure: (inout ImageHostSettings) -> Void = { _ in },
                             saveFails: Bool = false) -> ImageHostUploadService {
        let store = ImageHostSettingsStore(defaults: ImageHostFixtures.defaults(), secrets: secrets)
        store.update { settings in
            for host in hosts { settings.save(host) }
            configure(&settings)
        }
        for host in hosts { secrets.setSecret("secret-\(host.name)", for: host.id) }
        return ImageHostUploadService(
            settings: store, client: ImageHostClient(transport: transport),
            writeLink: { [unowned self] in copied.append($0) },
            recordClipboard: { [unowned self] _, upload in recorded.append(upload) },
            saveLocally: { [unowned self] png, _ in
                if saveFails { throw CocoaError(.fileWriteNoPermission) }
                saved.append(png)
                return URL(fileURLWithPath: "/tmp/shot.png")
            }
        )
    }

    private func waitUntilFinished(_ service: ImageHostUploadService, _ id: UUID) async {
        for _ in 0 ..< 400 {
            if service.jobs.first(where: { $0.id == id })?.isFinished ?? true, service.isIdle { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("upload did not finish")
    }

    func testSuccessCopiesTheLinkAndRecordsTheEntry() async throws {
        let service = makeService(FakeImageHostTransport())
        let id = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: nil)
        XCTAssertFalse(service.isIdle)
        await waitUntilFinished(service, id)
        let job = try XCTUnwrap(service.jobs.first)
        guard case let .succeeded(url, expiresAt) = job.state else { return XCTFail("\(job.state)") }
        XCTAssertTrue(url.hasPrefix("http://127.0.0.1:9000/shots/screenshots/"))
        XCTAssertTrue(url.hasSuffix(".png"))
        XCTAssertNil(expiresAt)
        XCTAssertEqual(copied, ["![](\(url))"])
        XCTAssertEqual(job.link, "![](\(url))")
        XCTAssertEqual(recorded, [ClipboardUpload(url: url, format: .markdown, hostName: "Local MinIO",
                                                  provider: .minio, expiresAt: nil)])
        XCTAssertEqual(job.timing.bytes, ImageHostFixtures.png.count)
        XCTAssertGreaterThanOrEqual(job.timing.total, job.timing.upload)
        XCTAssertTrue(saved.isEmpty)
        XCTAssertEqual(service.hostSettings.hosts[0].lastCheck?.succeeded, true)
        XCTAssertNotNil(service.hostSettings.hosts[0].lastUsed)
    }

    func testJPEGAndKeepLocalCopyAndPresignedExpiry() async throws {
        let transport = FakeImageHostTransport()
        let service = makeService(transport, hosts: [ImageHostFixtures.minio(linkKind: .presigned)]) {
            $0.imageFormat = .jpeg
            $0.keepsLocalCopy = true
            $0.copyFormat = .url
        }
        let id = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: nil)
        await waitUntilFinished(service, id)
        let sent = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertEqual(sent.body?.prefix(2), Data([0xFF, 0xD8]))
        XCTAssertTrue(sent.request.url?.path.hasSuffix(".jpg") == true)
        guard case let .succeeded(url, expiresAt) = service.jobs[0].state else { return XCTFail() }
        XCTAssertTrue(url.contains("X-Amz-Signature="))
        XCTAssertNotNil(expiresAt)
        XCTAssertEqual(copied, [url])
        XCTAssertEqual(saved, [ImageHostFixtures.png])
        XCTAssertEqual(service.jobs[0].savedLocally?.lastPathComponent, "shot.png")
    }

    func testFailureLeavesTheClipboardAloneAndCanBeRetriedElsewhere() async throws {
        let failing = ImageHostFixtures.minio(name: "Broken")
        var working = ImageHostFixtures.minio(name: "Working")
        working.bucket = "good"
        let transport = FakeImageHostTransport { request in
            request.url?.path.hasPrefix("/good/") == true ? (200, Data())
                : (403, Data("<Error><Code>AccessDenied</Code></Error>".utf8))
        }
        let service = makeService(transport, hosts: [failing, working])
        let id = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: failing.id)
        await waitUntilFinished(service, id)
        XCTAssertEqual(service.jobs[0].state, .failed(.accessDenied))
        XCTAssertTrue(copied.isEmpty)
        XCTAssertTrue(recorded.isEmpty)
        XCTAssertEqual(service.hostSettings.hosts[0].lastCheck?.succeeded, false)

        XCTAssertEqual(service.saveLocally(id)?.lastPathComponent, "shot.png")
        XCTAssertEqual(service.saveLocally(id)?.lastPathComponent, "shot.png")
        XCTAssertEqual(saved.count, 1, "saving twice writes once")

        service.retry(id, on: working.id)
        XCTAssertEqual(service.jobs[0].hostName, "Working")
        await waitUntilFinished(service, id)
        guard case .succeeded = service.jobs[0].state else { return XCTFail("\(service.jobs[0].state)") }
        XCTAssertEqual(copied.count, 1)
        XCTAssertEqual(recorded.first?.hostName, "Working")
    }

    func testMissingHostOrSecretFailsAtOnce() async {
        let empty = makeService(FakeImageHostTransport(), hosts: [])
        let first = empty.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: nil)
        XCTAssertEqual(empty.jobs.first { $0.id == first }?.state, .failed(.noHost))
        XCTAssertTrue(empty.isIdle)

        let host = ImageHostFixtures.minio()
        let service = makeService(FakeImageHostTransport(), hosts: [host])
        secrets.deleteSecret(for: host.id)
        let second = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: nil)
        XCTAssertEqual(service.jobs.first { $0.id == second }?.state, .failed(.missingSecret))
        XCTAssertTrue(copied.isEmpty)
    }

    func testCancelStopsTheUploadQuietly() async {
        let transport = FakeImageHostTransport()
        transport.delay = .seconds(5)
        let service = makeService(transport)
        let id = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: nil)
        try? await Task.sleep(for: .milliseconds(30))
        service.cancel(id)
        await waitUntilFinished(service, id)
        XCTAssertEqual(service.jobs[0].state, .cancelled)
        XCTAssertTrue(copied.isEmpty)
        XCTAssertNil(service.hostSettings.hosts[0].lastCheck, "a cancel says nothing about the host")
        service.dismiss(id)
        XCTAssertTrue(service.jobs.isEmpty)
    }

    func testSwitchingTheFormatRewritesTheClipboardAndIsRemembered() async throws {
        let service = makeService(FakeImageHostTransport())
        let id = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: nil)
        await waitUntilFinished(service, id)
        guard case let .succeeded(url, _) = service.jobs[0].state else { return XCTFail() }
        service.copy(id, as: .html)
        XCTAssertEqual(copied.last, "<img src=\"\(url)\" alt=\"\">")
        XCTAssertEqual(service.jobs[0].format, .html)
        XCTAssertEqual(service.hostSettings.copyFormat, .html)
        service.copy(UUID(), as: .url)
        XCTAssertEqual(copied.count, 2)
    }

    func testProgressIsReportedAndThrottled() async {
        let service = makeService(FakeImageHostTransport())
        var progress: [Double] = []
        let observation = service.$jobs.sink { jobs in
            if case let .uploading(value) = jobs.first?.state { progress.append(value) }
        }
        let id = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: nil)
        await waitUntilFinished(service, id)
        observation.cancel()
        XCTAssertEqual(progress.first, 0)
        XCTAssertEqual(progress, progress.sorted(), "progress only moves forward")
    }

    func testSaveFailureIsReported() {
        let service = makeService(FakeImageHostTransport(), saveFails: true)
        let id = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: nil)
        XCTAssertNil(service.saveLocally(id))
        XCTAssertNil(service.saveLocally(UUID()))
        service.dismiss(id)
    }

    func testEncodingAndFilenames() throws {
        XCTAssertEqual(try ImageHostUploadService.encode(ImageHostFixtures.png, as: .png), ImageHostFixtures.png)
        XCTAssertThrowsError(try ImageHostUploadService.encode(Data("x".utf8), as: .jpeg)) {
            XCTAssertEqual($0 as? ImageHostError, .encodingFailed)
        }
        XCTAssertTrue(ImageHostUploadService.filename(for: Date()).hasPrefix("screenshot-"))
    }

    func testOpenSettingsCallsTheHandler() {
        let service = makeService(FakeImageHostTransport())
        var opened = false
        service.onOpenSettings = { opened = true }
        service.openSettings()
        XCTAssertTrue(opened)
    }
}
