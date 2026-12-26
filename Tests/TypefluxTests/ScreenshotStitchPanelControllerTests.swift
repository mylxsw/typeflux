import AppKit
@testable import Typeflux
import XCTest

/// The stitch panel's window and its buttons, as `ScreenshotCoordinator` drives them.
@MainActor
final class ScreenshotStitchPanelControllerTests: XCTestCase {
    private var events: [ScreenshotStitchEvent] = []
    private var controller: ScreenshotStitchPanelController!
    private var directory: URL!
    nonisolated(unsafe) private var entries: [ClipboardEntry] = []

    override func setUp() async throws {
        try await super.setUp()
        events = []
        directory = ClipboardTestSupport.temporaryDirectory("StitchPanel")
        let defaults = UserDefaults(suiteName: "StitchPanel-\(UUID().uuidString)")!
        controller = ScreenshotStitchPanelController(settingsStore: ScreenshotStitchSettingsStore(defaults: defaults),
                                                     clipboardEntries: { [weak self] in self?.entries ?? [] })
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

    func testMarkupStaysInThePanelAndClosingRequiresConfirmation() async throws {
        open([image(240, 240)])
        let model = try XCTUnwrap(controller.model)
        let panel = try XCTUnwrap(controller.panel)
        await model.settle()
        let frame = try XCTUnwrap(model.preview?.annotationGeometry.images.first?.visible)
        let editor = model.markup
        editor.selectTool(.arrow)
        let start = CGPoint(x: frame.minX + 12, y: frame.minY + 12)
        let end = CGPoint(x: frame.midX, y: frame.midY)
        XCTAssertEqual(editor.press(at: start, clickCount: 1, shift: false, reach: 10), .handled)
        editor.drag(to: end, shift: false)
        editor.release(at: end, shift: false)
        XCTAssertTrue(editor.isAnnotating)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(model.marks.count, 1)

        XCTAssertFalse(controller.windowShouldClose(panel))
        XCTAssertTrue(editor.asksToClose)
        editor.answerClose(discard: false)
        XCTAssertTrue(controller.panel === panel)
        XCTAssertFalse(editor.asksToClose)

        controller.perform(.copy)
        await controller.work?.value
        XCTAssertFalse(controller.isOpen)
        guard case .deliver(_, _, .copy) = events.first else { return XCTFail("\(events)") }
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

    func testFilesAndDropsJoinTheStripWithNotices() async throws {
        let first = try file("a.png"), second = try file("b.png")
        let notes = directory.appendingPathComponent("notes.txt"), broken = directory.appendingPathComponent("c.png")
        for url in [notes, broken] { try Data("notes".utf8).write(to: url) }
        open([image()])
        await controller.model?.settle()
        controller.perform(.drop([notes, second, broken]))
        await controller.work?.value
        await controller.model?.settle()
        XCTAssertEqual(controller.model?.items.compactMap(\.url?.lastPathComponent), ["b.png"])
        guard case .notice(.imageUnreadable) = events.last else { return XCTFail("\(events)") }

        var asked = 0
        controller.chooseFiles = { completion in asked += 1; completion([first]) }
        controller.perform(.addFiles)
        await controller.work?.value
        await controller.model?.settle()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(controller.model?.items.compactMap(\.url?.lastPathComponent), ["b.png", "a.png"])
    }

    func testOpeningWithoutImagesPicksThemFirst() async throws {
        let first = try file("a.png"), second = try file("b.png")
        entries = [ScreenshotStitchPickerTests.entry(first, now: Date()),
                   ScreenshotStitchPickerTests.entry(second, now: Date().addingTimeInterval(-60))]
        XCTAssertEqual(open([]), 0)
        let picker = controller.picker
        XCTAssertTrue(picker.isActive)
        await picker.settle()
        XCTAssertEqual(picker.candidates.map(\.url), [first, second])
        controller.perform(.stitch)
        XCTAssertTrue(picker.isActive, "Nothing is picked yet")
        controller.perform(.togglePick(picker.candidates[1].id))
        controller.perform(.togglePick(picker.candidates[0].id))
        XCTAssertEqual(open([image()]), 1, "A capture joins the pick")
        controller.perform(.stitch)
        XCTAssertFalse(picker.isActive)
        await controller.model?.settle()
        let model = try XCTUnwrap(controller.model)
        XCTAssertEqual(model.items.map(\.url), [second, first, nil])
        XCTAssertFalse(model.canUndo)

        // "+" picks again from the strip; Cancel leaves it as it was, then closes.
        let ids = model.items.map(\.id)
        controller.perform(.pick)
        XCTAssertEqual(picker.picked.count, 3)
        controller.perform(.togglePick(picker.picked[0]))
        picker.isQuickLooking = true
        XCTAssertEqual(controller.panel?.standardWindowButton(.closeButton)?.isHidden, true)
        controller.perform(.cancel)
        XCTAssertFalse(picker.isQuickLooking)
        XCTAssertTrue(picker.isActive)
        XCTAssertEqual(controller.panel?.standardWindowButton(.closeButton)?.isHidden, false)
        controller.perform(.cancel)
        XCTAssertFalse(picker.isActive)
        XCTAssertEqual(model.items.map(\.id), ids)
        controller.perform(.cancel)
        XCTAssertFalse(controller.isOpen)
    }

    func testPickingFilesReportsWhatIsLeftOut() async throws {
        open([])
        let broken = directory.appendingPathComponent("c.png"), good = try file("a.png")
        try Data("notes".utf8).write(to: broken)
        controller.add([broken])
        await controller.picker.settle()
        guard case .notice(.imageUnreadable) = events.last else { return XCTFail("\(events)") }
        open(Array(repeating: image(), count: ScreenshotStitchModel.maxItems))
        controller.perform(.capture)
        XCTAssertTrue(controller.isVisible, "No room for another capture")
        controller.add([good])
        await controller.picker.settle()
        guard case .notice(.stitchFull) = events.last else { return XCTFail("\(events)") }
        controller.perform(.togglePick(ScreenshotStitchPicker.id(for: good)))
        XCTAssertEqual(events.count, 3)
        controller.perform(.cancel)
        XCTAssertFalse(controller.isOpen, "With nothing to go back to, Cancel closes")
    }

    func testUnreadablePicksReturnToPicking() async throws {
        let url = try file("a.png")
        entries = [ScreenshotStitchPickerTests.entry(url, now: Date())]
        open([])
        await controller.picker.settle()
        controller.perform(.togglePick(ScreenshotStitchPicker.id(for: url)))
        try FileManager.default.removeItem(at: url)
        controller.perform(.stitch)
        await controller.model?.settle()
        guard case .notice(.imageUnreadable) = events.last else { return XCTFail("\(events)") }
        XCTAssertTrue(controller.picker.isActive)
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
