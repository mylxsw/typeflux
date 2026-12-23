import AppKit
@testable import Typeflux
import XCTest

/// The stitch panel's window and its buttons, as `ScreenshotCoordinator` drives them.
@MainActor
final class ScreenshotStitchPanelControllerTests: XCTestCase {
    private var events: [ScreenshotStitchEvent] = []
    private var controller: ScreenshotStitchPanelController!
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        events = []
        directory = ClipboardTestSupport.temporaryDirectory("StitchPanel")
        let defaults = UserDefaults(suiteName: "StitchPanel-\(UUID().uuidString)")!
        controller = ScreenshotStitchPanelController(settingsStore: ScreenshotStitchSettingsStore(defaults: defaults),
                                                     clipboardImages: { [directory] in directory! })
    }

    override func tearDown() async throws {
        controller.close()
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private var screen: CGRect { NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900) }

    private func image(_ width: Int = 60, _ height: Int = 40) -> ScreenshotLoadedImage {
        ScreenshotLoadedImage(image: ScreenCaptureTestSupport.image(width: width, height: height), scale: 2,
                              url: nil, type: .png)
    }

    @discardableResult
    private func open(_ images: [ScreenshotLoadedImage]) -> Int {
        controller.open(adding: images, on: screen) { [weak self] in self?.events.append($0) }
    }

    private func file(_ name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try ScreenshotImageExporter.png(ScreenCaptureTestSupport.image(width: 30, height: 20), scale: 1).write(to: url)
        return url
    }

    func testOpeningShowsOnePanelAndAddsUpToTheLimit() async {
        controller.show()
        XCTAssertNil(controller.panel, "Nothing to show before it opens")
        XCTAssertEqual(open([image(), image()]), 2)
        XCTAssertTrue(controller.isOpen)
        XCTAssertTrue(controller.isVisible)
        let panel = controller.panel
        XCTAssertEqual(panel?.title, L("screenshot.stitch.title"))
        XCTAssertTrue(panel?.canBecomeKey ?? false)
        XCTAssertEqual(panel?.isMovableByWindowBackground, false, "Drags in the panel reorder and trim")
        XCTAssertTrue(panel?.titlebarAppearsTransparent ?? false)
        XCTAssertEqual(open(Array(repeating: image(), count: ScreenshotStitchModel.maxItems)),
                       ScreenshotStitchModel.maxItems - 2)
        XCTAssertTrue(controller.panel === panel, "Adding reuses the open panel")
        await controller.model?.settle()
        XCTAssertEqual(controller.model?.items.count, ScreenshotStitchModel.maxItems)
    }

    func testCopyAndSaveCloseThePanelAndDeliverOnce() async {
        open([image(), image(80, 30)])
        await controller.model?.settle()
        controller.perform(.copy)
        controller.perform(.copy)
        await controller.work?.value
        await controller.model?.settle()
        XCTAssertFalse(controller.isOpen)
        XCTAssertEqual(events.count, 1)
        guard case let .deliver(joined, scale, action) = events.first else { return XCTFail("\(events)") }
        XCTAssertEqual(action, .copy)
        XCTAssertEqual(scale, 2)
        XCTAssertGreaterThan(joined.height, 80)

        open([image()])
        await controller.model?.settle()
        controller.perform(.save)
        await controller.work?.value
        await controller.model?.settle()
        guard case .deliver(_, _, .save) = events.last else { return XCTFail("\(events)") }
    }

    func testAnnotateHidesThePanelUntilItIsShownAgain() async {
        open([image(), image()])
        controller.model?.update { $0.mode = .seamless }
        await controller.model?.settle()
        controller.perform(.annotate)
        await controller.work?.value
        await controller.model?.settle()
        XCTAssertTrue(controller.isOpen)
        XCTAssertFalse(controller.isVisible)
        guard case let .annotate(_, _, count, mode) = events.first else { return XCTFail("\(events)") }
        XCTAssertEqual(count, 2)
        XCTAssertEqual(mode, .seamless)
        controller.show()
        XCTAssertTrue(controller.isVisible)
    }

    func testCaptureHidesThePanelWhenThereIsRoom() async {
        open(Array(repeating: image(), count: ScreenshotStitchModel.maxItems))
        await controller.model?.settle()
        controller.perform(.capture)
        XCTAssertTrue(events.isEmpty, "A full stitch takes no more captures")
        XCTAssertTrue(controller.isVisible)
        if let model = controller.model { model.remove(model.items[0].id) }
        controller.perform(.capture)
        XCTAssertFalse(controller.isVisible)
        guard case .capture = events.first else { return XCTFail("\(events)") }
    }

    func testClipboardImagesFilesAndDropsAreLoadedAndToggled() async throws {
        let first = try file("a.png"), second = try file("b.png")
        try Data("notes".utf8).write(to: directory.appendingPathComponent("notes.txt"))
        XCTAssertEqual(Set(controller.recentClipboardImages().map(\.lastPathComponent)), ["a.png", "b.png"])
        XCTAssertEqual(controller.recentClipboardImages(limit: 1).count, 1)

        open([])
        controller.perform(.toggleClipboardImage(first))
        controller.perform(.toggleClipboardImage(first)) // a second click while it loads
        await controller.work?.value
        await controller.model?.settle()
        XCTAssertTrue(controller.model?.contains(first) ?? false)
        XCTAssertEqual(controller.model?.items.count, 1)
        controller.perform(.toggleClipboardImage(first))
        XCTAssertFalse(controller.model?.contains(first) ?? true)

        controller.perform(.drop([directory.appendingPathComponent("notes.txt"), second]))
        await controller.work?.value
        await controller.model?.settle()
        XCTAssertEqual(controller.model?.items.compactMap(\.url?.lastPathComponent), ["b.png"])

        var asked = 0
        controller.chooseFiles = { completion in asked += 1; completion([first]) }
        controller.perform(.addFiles)
        await controller.work?.value
        await controller.model?.settle()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(controller.model?.items.compactMap(\.url?.lastPathComponent), ["b.png", "a.png"])
    }

    func testPanelIsResizableAndItsContentFillsTheNewSize() async throws {
        open([image()])
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertTrue(panel.styleMask.contains(.resizable))
        XCTAssertEqual(panel.minSize, ScreenshotStitchView.minimumSize)
        let original = panel.frame
        let width = original.width + 100 <= screen.width - 40
            ? original.width + 100 : max(ScreenshotStitchView.minimumSize.width, original.width - 100)
        let height = original.height + 60 <= screen.height - 40
            ? original.height + 60 : max(ScreenshotStitchView.minimumSize.height, original.height - 60)
        XCTAssertNotEqual(CGSize(width: width, height: height), original.size)
        let target = CGRect(x: original.midX - width / 2, y: original.midY - height / 2,
                            width: width, height: height)
        panel.setFrame(target, display: true)
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.frame.size.width, width, accuracy: 0.5)
        XCTAssertEqual(panel.frame.size.height, height, accuracy: 0.5)
        XCTAssertEqual(panel.contentView?.frame.size.width ?? 0, width, accuracy: 0.5)
        XCTAssertEqual(panel.contentView?.frame.size.height ?? 0, height, accuracy: 0.5)
        await controller.model?.settle()
    }

    func testCancelAndTheCloseButtonEndTheStitch() throws {
        open([image()])
        controller.perform(.cancel)
        XCTAssertFalse(controller.isOpen)
        XCTAssertNil(controller.panel)
        controller.perform(.copy)
        controller.add([URL(fileURLWithPath: "/tmp/x.png")])
        XCTAssertNil(controller.work)

        open([image()])
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertFalse(controller.windowShouldClose(panel))
        XCTAssertFalse(controller.isOpen)
        XCTAssertTrue(events.isEmpty)
    }
}
