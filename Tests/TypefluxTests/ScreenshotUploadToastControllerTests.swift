import AppKit
@testable import Typeflux
import XCTest

@MainActor
final class ScreenshotUploadToastControllerTests: XCTestCase {
    private var copied: [String] = []
    private var opened: [URL] = []
    private var revealed: [URL] = []
    private var settingsOpened = 0
    private var secrets = InMemoryImageHostSecrets()
    private var controller: ScreenshotUploadToastController?

    override func setUp() async throws {
        copied = []
        opened = []
        revealed = []
        settingsOpened = 0
        secrets = InMemoryImageHostSecrets()
    }

    override func tearDown() async throws {
        controller?.panel?.orderOut(nil)
        controller = nil
    }

    private func makeService(_ transport: FakeImageHostTransport, hosts: [ImageHost]) -> ImageHostUploadService {
        let store = ImageHostSettingsStore(defaults: ImageHostFixtures.defaults(), secrets: secrets)
        store.update { settings in hosts.forEach { settings.save($0) } }
        hosts.forEach { secrets.setSecret("secret", for: $0.id) }
        let service = ImageHostUploadService(
            settings: store, client: ImageHostClient(transport: transport),
            writeLink: { [unowned self] in copied.append($0) }, recordClipboard: { _, _ in },
            saveLocally: { _, _ in URL(fileURLWithPath: "/tmp/saved.png") }
        )
        service.onOpenSettings = { [unowned self] in settingsOpened += 1 }
        return service
    }

    private func makeController(_ service: ImageHostUploadService) -> ScreenshotUploadToastController {
        let controller = ScreenshotUploadToastController(service: service, openURL: { [unowned self] in opened.append($0) },
                                                         reveal: { [unowned self] in revealed.append($0) })
        self.controller = controller
        return controller
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0 ..< 400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition())
    }

    func testVisibleJobsSkipCancelledAndKeepTheNewestThree() {
        func job(_ state: ImageHostUploadJob.State) -> ImageHostUploadJob {
            ImageHostUploadJob(id: UUID(), hostID: UUID(), hostName: "A", provider: .r2, state: state, format: .url,
                               png: Data(), pixelWidth: 1, pixelHeight: 1, createdAt: Date())
        }
        let jobs = [job(.failed(.offline)), job(.cancelled), job(.uploading(progress: 0)),
                    job(.succeeded(url: "https://x", expiresAt: nil)), job(.failed(.timedOut))]
        XCTAssertEqual(ScreenshotUploadToastController.visibleJobs(jobs).map(\.id),
                       [jobs[2].id, jobs[3].id, jobs[4].id])
        XCTAssertNotNil(ScreenshotUploadToastController.thumbnail(of: ImageHostFixtures.png))
        XCTAssertNil(ScreenshotUploadToastController.thumbnail(of: Data("x".utf8)))
    }

    func testSuccessShowsTheCardThenHidesItUnlessHovered() async throws {
        let service = makeService(FakeImageHostTransport(), hosts: [ImageHostFixtures.minio()])
        let controller = makeController(service)
        controller.hideDelay = 0.1
        let id = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: nil)
        await wait { controller.panel?.isVisible == true }
        await wait { service.jobs.first?.link != nil }
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertGreaterThan(panel.frame.width, 200)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))

        controller.setHovered(true)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(service.jobs.map(\.id), [id], "hovering keeps the card")

        controller.perform(.format(id, .html))
        XCTAssertTrue(copied.last?.hasPrefix("<img src=") == true)
        controller.perform(.open(id))
        XCTAssertEqual(opened.count, 1)
        controller.perform(.reveal(URL(fileURLWithPath: "/tmp/x.png")))
        XCTAssertEqual(revealed.count, 1)

        controller.setHovered(false)
        await wait { service.jobs.isEmpty }
        await wait { controller.panel?.isVisible == false }
    }

    func testFailureStaysAndOffersItsWaysOut() async throws {
        let transport = FakeImageHostTransport { _ in (403, Data("<Code>AccessDenied</Code>".utf8)) }
        let first = ImageHostFixtures.minio(name: "First"), second = ImageHostFixtures.minio(name: "Second")
        let service = makeService(transport, hosts: [first, second])
        let controller = makeController(service)
        controller.hideDelay = 0.05
        let id = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: first.id)
        await wait { service.jobs.first?.isFinished == true }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(service.jobs.first?.state, .failed(.accessDenied), "a failure does not hide by itself")
        XCTAssertTrue(controller.panel?.isVisible == true)

        controller.perform(.open(id))
        XCTAssertTrue(opened.isEmpty, "nothing to open")
        controller.perform(.saveLocally(id))
        XCTAssertEqual(service.jobs.first?.savedLocally?.lastPathComponent, "saved.png")

        transport.delay = .seconds(5)
        controller.perform(.retry(id, host: second.id))
        XCTAssertEqual(service.jobs.first?.hostName, "Second")
        controller.perform(.cancel(id))
        await wait { service.jobs.isEmpty }

        let next = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: first.id)
        controller.perform(.settings(next))
        XCTAssertEqual(settingsOpened, 1)
        XCTAssertTrue(service.jobs.isEmpty)
        let last = service.upload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, to: first.id)
        controller.perform(.dismiss(last))
        await wait { controller.panel?.isVisible == false }
    }
}
