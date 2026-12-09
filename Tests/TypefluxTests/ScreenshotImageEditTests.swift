import AppKit
@testable import Typeflux
import UniformTypeIdentifiers
import XCTest

/// Opened images in the long image editor: the crop tool, the leave card, the source's options and keys.
@MainActor
final class ScreenshotImageEditTests: XCTestCase {
    private typealias Key = ScreenshotOverlayView.Key

    /// A 2× image of 200 × 100 points.
    private func makeCanvas(options: ScreenshotLongImageOptions = ScreenshotLongImageOptions(allowsCrop: true))
        -> (ScreenshotLongImageCanvas, () -> [ScreenshotLongImageCanvas.Event]) {
        let canvas = ScreenshotLongImageCanvas(image: ScreenCaptureTestSupport.image(width: 400, height: 200), scale: 2)
        canvas.options = options
        var events: [ScreenshotLongImageCanvas.Event] = []
        canvas.onEvent = { events.append($0) }
        return (canvas, { events })
    }

    private func drag(_ canvas: ScreenshotLongImageCanvas, from start: CGPoint, to end: CGPoint) {
        canvas.mouseDown(at: start, clickCount: 1)
        canvas.mouseDragged(to: end)
        canvas.mouseUp(at: end)
    }

    // MARK: Crop

    func testCropStartsOnTheWholeImageAndAppliesASnappedBox() {
        let (canvas, _) = makeCanvas()
        XCTAssertTrue(canvas.handleKeyDown(Key.keyX, modifiers: []))
        XCTAssertTrue(canvas.isCropping)
        XCTAssertEqual(canvas.cropDraft, canvas.bounds)
        XCTAssertTrue(canvas.toolbarState.isCropping)
        // Drag the top left corner in.
        drag(canvas, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 20.2, y: 10.3))
        XCTAssertEqual(canvas.cropDraft?.minX ?? 0, 20.2, accuracy: 0.01)
        XCTAssertTrue(canvas.handleKeyDown(Key.returnKey, modifiers: []))
        XCTAssertFalse(canvas.isCropping)
        XCTAssertEqual(canvas.crop, CGRect(x: 20, y: 10.5, width: 180, height: 89.5))
        XCTAssertEqual(canvas.keptRect, canvas.crop)
        XCTAssertTrue(canvas.hasEdits)
        XCTAssertTrue(canvas.toolbarState.canUndo)
    }

    func testCropUndoAndRedoInterleaveWithMarks() {
        let (canvas, _) = makeCanvas()
        canvas.perform(.tool(.rect))
        drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 50))
        XCTAssertEqual(canvas.editor.document.annotations.count, 1)
        canvas.perform(.crop)
        drag(canvas, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 150, y: 80))
        canvas.perform(.applyCrop)
        let crop = canvas.crop
        XCTAssertNotNil(crop)
        // The rectangle tool is still on: choosing it again would turn it off.
        drag(canvas, from: CGPoint(x: 60, y: 10), to: CGPoint(x: 90, y: 40))
        XCTAssertEqual(canvas.editor.document.annotations.count, 2)

        canvas.perform(.undo) // the second mark
        XCTAssertEqual(canvas.editor.document.annotations.count, 1)
        XCTAssertEqual(canvas.crop, crop)
        canvas.perform(.undo) // the crop
        XCTAssertNil(canvas.crop)
        XCTAssertEqual(canvas.editor.document.annotations.count, 1)
        canvas.perform(.undo) // the first mark
        XCTAssertTrue(canvas.editor.document.annotations.isEmpty)
        XCTAssertFalse(canvas.toolbarState.canUndo)

        canvas.perform(.redo)
        XCTAssertEqual(canvas.editor.document.annotations.count, 1)
        XCTAssertNil(canvas.crop)
        XCTAssertTrue(canvas.handleKeyDown(Key.keyZ, modifiers: [.command, .shift]))
        XCTAssertEqual(canvas.crop, crop)
        XCTAssertTrue(canvas.handleKeyDown(Key.keyZ, modifiers: [.command, .shift]))
        XCTAssertEqual(canvas.editor.document.annotations.count, 2)
        XCTAssertFalse(canvas.toolbarState.canRedo)
    }

    func testANewMarkAfterAnUndoneCropDropsItsRedo() {
        let (canvas, _) = makeCanvas()
        canvas.perform(.crop)
        drag(canvas, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 100, y: 50))
        canvas.perform(.applyCrop)
        canvas.perform(.undo)
        XCTAssertTrue(canvas.toolbarState.canRedo)
        canvas.perform(.tool(.rect))
        drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 50))
        XCTAssertFalse(canvas.toolbarState.canRedo)
    }

    func testCropAspectResetCancelAndKeys() {
        let (canvas, _) = makeCanvas()
        canvas.perform(.crop)
        canvas.perform(.cropAspect(.square))
        XCTAssertEqual(canvas.cropDraft, CGRect(x: 50, y: 0, width: 100, height: 100))
        XCTAssertEqual(canvas.toolbarState.cropAspect, .square)
        canvas.perform(.resetCrop)
        XCTAssertEqual(canvas.cropDraft, canvas.bounds)
        XCTAssertEqual(canvas.cropAspect, .free)
        // A full-size box removes the crop rather than keeping one.
        canvas.perform(.applyCrop)
        XCTAssertNil(canvas.crop)
        XCTAssertFalse(canvas.toolbarState.canUndo)

        canvas.perform(.crop)
        XCTAssertTrue(canvas.handleKeyDown(Key.escape, modifiers: []))
        XCTAssertFalse(canvas.isCropping)
        canvas.perform(.crop)
        canvas.perform(.crop)
        XCTAssertFalse(canvas.isCropping, "The crop button toggles")
        canvas.startCrop()
        // While cropping, other keys do nothing; ⌘ keys are not taken.
        XCTAssertTrue(canvas.handleKeyDown(ScreenshotAnnotationTool.rect.keyCode, modifiers: []))
        XCTAssertNil(canvas.editor.tool)
        XCTAssertFalse(canvas.handleKeyDown(Key.keyS, modifiers: .command))
        XCTAssertTrue(canvas.handleKeyDown(Key.keyX, modifiers: []))
        XCTAssertFalse(canvas.isCropping)
    }

    func testCropDraggingOutsideDrawsANewBoxAndTinyBoxesAreUndone() {
        let (canvas, _) = makeCanvas()
        canvas.startCrop()
        drag(canvas, from: CGPoint(x: 100, y: 50), to: CGPoint(x: 101, y: 51))
        XCTAssertEqual(canvas.cropDraft, canvas.bounds, "Moving a box as large as the image keeps it")
        canvas.perform(.cropAspect(.square))
        XCTAssertEqual(canvas.cropDraft, CGRect(x: 50, y: 0, width: 100, height: 100))
        // Outside the box: a new one, square.
        drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 30, y: 90))
        XCTAssertEqual(canvas.cropDraft, CGRect(x: 10, y: 50, width: 40, height: 40))
        canvas.perform(.cropAspect(.free))
        XCTAssertEqual(canvas.cropDraft, CGRect(x: 10, y: 50, width: 40, height: 40))
        // Too small to keep: the box stays as it was.
        drag(canvas, from: CGPoint(x: 150, y: 5), to: CGPoint(x: 153, y: 8))
        XCTAssertEqual(canvas.cropDraft, CGRect(x: 10, y: 50, width: 40, height: 40))
    }

    func testCropIsOnlyOfferedForOpenedImages() {
        let (canvas, _) = makeCanvas(options: ScreenshotLongImageOptions())
        XCTAssertFalse(canvas.toolbarState.showsCrop)
        canvas.startCrop()
        XCTAssertFalse(canvas.isCropping)
    }

    func testFinishingWhileCroppingKeepsTheBox() {
        let (canvas, events) = makeCanvas()
        canvas.startCrop()
        drag(canvas, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 100, y: 50))
        canvas.perform(.copy)
        XCTAssertEqual(canvas.crop, CGRect(x: 0, y: 0, width: 100, height: 50))
        guard case .finish(.copy, _)? = events().last else { return XCTFail("No finish") }
    }

    // MARK: Leaving

    func testBackAsksFirstWhenSomethingWasMarked() {
        var options = ScreenshotLongImageOptions(allowsCrop: true)
        options.showsBack = true
        let (canvas, events) = makeCanvas(options: options)
        XCTAssertTrue(canvas.handleKeyDown(Key.escape, modifiers: []))
        XCTAssertEqual(events(), [.back], "Nothing to lose: straight back")

        canvas.perform(.tool(.rect))
        drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 50))
        XCTAssertTrue(canvas.handleKeyDown(Key.escape, modifiers: []))
        XCTAssertEqual(canvas.leavePrompt, .back)
        XCTAssertEqual(canvas.toolbarState.leavePrompt, .back)
        XCTAssertTrue(canvas.handleKeyDown(Key.escape, modifiers: []))
        XCTAssertNil(canvas.leavePrompt, "esc closes the card")
        canvas.perform(.back)
        canvas.perform(.dismissLeavePrompt)
        XCTAssertNil(canvas.leavePrompt)
        canvas.perform(.back)
        canvas.perform(.confirmLeave)
        XCTAssertEqual(events(), [.back, .back])
        // ✕ and ⌘W end the stitch at once.
        canvas.perform(.cancel)
        XCTAssertTrue(canvas.handleKeyDown(ScreenshotLongImageCanvas.keyW, modifiers: .command))
        XCTAssertEqual(events().suffix(2), [.cancelled, .cancelled])
        XCTAssertTrue(canvas.toolbarState.showsBack)
    }

    func testClosingAnEditedFileAsksAndOffersACopy() {
        var options = ScreenshotLongImageOptions(allowsCrop: true)
        options.savesCopy = true
        let (canvas, events) = makeCanvas(options: options)
        canvas.perform(.tool(.rect))
        drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 50))
        canvas.perform(.cancel)
        XCTAssertEqual(canvas.leavePrompt, .close(savesCopy: true))
        XCTAssertEqual(ScreenshotLeavePrompt.close(savesCopy: true).key, "close")
        XCTAssertEqual(ScreenshotLeavePrompt.back.key, "back")
        // Leaving again while asked goes ahead.
        canvas.perform(.cancel)
        XCTAssertEqual(events(), [.cancelled])
    }

    func testAScrollingCaptureClosesWithoutAsking() {
        let (canvas, events) = makeCanvas(options: ScreenshotLongImageOptions())
        canvas.perform(.tool(.rect))
        drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 50))
        XCTAssertTrue(canvas.handleKeyDown(Key.escape, modifiers: []))
        XCTAssertEqual(events(), [.cancelled])
    }

    // MARK: Source options and keys

    func testFileOptionsAndShortcuts() {
        var options = ScreenshotLongImageOptions(allowsCrop: true)
        options.canReplaceOriginal = true
        options.canAddToStitch = true
        options.savesCopy = true
        let (canvas, events) = makeCanvas(options: options)
        let state = canvas.toolbarState
        XCTAssertTrue(state.canReplaceOriginal)
        XCTAssertTrue(state.canAddToStitch)
        XCTAssertTrue(state.savesCopy)
        XCTAssertTrue(canvas.handleKeyDown(Key.keyS, modifiers: [.command, .option]))
        XCTAssertTrue(canvas.handleKeyDown(ScreenshotLongImageCanvas.keyJ, modifiers: .command))
        canvas.perform(.replaceOriginal)
        canvas.perform(.addToStitch)
        let actions = events().compactMap { event -> ScreenshotOutputAction? in
            if case let .finish(action, _) = event { return action }
            return nil
        }
        XCTAssertEqual(actions, [.replaceOriginal, .addToStitch, .replaceOriginal, .addToStitch])
    }

    func testShortcutsAreIgnoredWhenTheSourceDoesNotOfferThem() {
        let (canvas, events) = makeCanvas(options: ScreenshotLongImageOptions())
        XCTAssertFalse(canvas.handleKeyDown(ScreenshotLongImageCanvas.keyJ, modifiers: .command))
        XCTAssertFalse(canvas.handleKeyDown(ScreenshotLongImageCanvas.keyW, modifiers: .command))
        XCTAssertTrue(events().isEmpty)
    }

    func testEditSourceOptions() {
        let file = ScreenshotEditSource.file(URL(fileURLWithPath: "/Users/me/Pictures/chat.jpg"), .jpeg)
            .options(home: "/Users/me")
        XCTAssertEqual(file.title, "chat.jpg")
        XCTAssertEqual(file.detail, "~/Pictures")
        XCTAssertTrue(file.allowsCrop && file.savesCopy && file.canReplaceOriginal && file.canAddToStitch)
        XCTAssertFalse(file.showsBack)
        let gif = ScreenshotEditSource.file(URL(fileURLWithPath: "/tmp/a.gif"), .gif).options(home: "/Users/me")
        XCTAssertFalse(gif.canReplaceOriginal)
        XCTAssertEqual(gif.detail, "/tmp")
        XCTAssertFalse(ScreenshotEditSource.file(URL(fileURLWithPath: "/a.png"), nil).options().canReplaceOriginal)
        let clipboard = ScreenshotEditSource.clipboard.options()
        XCTAssertEqual(clipboard.title, L("screenshot.edit.clipboardImage"))
        XCTAssertFalse(clipboard.savesCopy)
        XCTAssertTrue(clipboard.canAddToStitch)
        let stitch = ScreenshotEditSource.stitch(count: 3, mode: .gap).options()
        XCTAssertTrue(stitch.showsBack)
        XCTAssertFalse(stitch.canAddToStitch)
        XCTAssertEqual(stitch.detail, L("screenshot.stitch.resultDetail", 3, L("screenshot.stitch.mode.gap")))
        XCTAssertEqual(ScreenshotEditSource.abbreviated("/Users/me", home: "/Users/me"), "~")
        XCTAssertEqual(ScreenshotEditSource.abbreviated("/Users/meow/x", home: "/Users/me"), "/Users/meow/x")
        XCTAssertEqual(ScreenshotEditSource.abbreviated("/x", home: ""), "/x")
        XCTAssertEqual([ScreenshotEditSource.clipboard, .stitch(count: 1, mode: .seamless)].map(\.analyticsName),
                       ["clipboard", "stitch"])
    }

    func testOpenRequestRoundTrips() throws {
        let request = FeatureScreenshotOpenRequest(urls: [URL(fileURLWithPath: "/a b/c.png")], intent: .stitch,
                                                   fromClipboard: true)
        XCTAssertEqual(request.command.action, FeatureScreenshotOpenRequest.action)
        XCTAssertEqual(request.command.destination, .screenshot)
        let decoded = try JSONDecoder().decode(FeatureScreenshotOpenRequest.self, from: request.command.payload)
        XCTAssertEqual(decoded, request)
        XCTAssertEqual(decoded.urls.first?.path, "/a b/c.png")
    }

    // MARK: Editor view

    func testTheInfoLineNamesTheImageAndItsCroppedSize() {
        var options = ScreenshotLongImageOptions(allowsCrop: true)
        options.title = "chat.png"
        options.detail = "~/Pictures"
        let whole = ScreenshotLongImageEditorView.infoText(options: options, kept: CGRect(x: 0, y: 0, width: 200,
                                                                                          height: 100),
                                                           scale: 2, isCropped: false, zoom: 0.5)
        XCTAssertEqual(whole, "chat.png · ~/Pictures · 400 × 200 px · 50%")
        let cropped = ScreenshotLongImageEditorView.infoText(options: ScreenshotLongImageOptions(),
                                                             kept: CGRect(x: 0, y: 0, width: 50, height: 20),
                                                             scale: 2, isCropped: true, zoom: 1)
        XCTAssertEqual(cropped, L("screenshot.crop.size", "100 × 40 px") + " · 100%")
    }

    func testTheControllerReportsTheCropAndBack() throws {
        let controller = ScreenshotLongImageEditorController(primaryDisplayHeight: { 900 })
        let image = ScreenCaptureTestSupport.image(width: 400, height: 200)
        let display = ScreenSnapshot.Display(id: 0, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 2,
                                             image: image)
        var events: [ScreenshotOverlayEvent] = []
        var options = ScreenshotLongImageOptions(allowsCrop: true)
        options.showsBack = true
        controller.present(display, on: CGRect(x: 0, y: 0, width: 1200, height: 900), options: options) {
            events.append($0)
        }
        defer { controller.dismiss() }
        let canvas = try XCTUnwrap(controller.editorView?.canvas)
        XCTAssertEqual(canvas.options, options)
        canvas.startCrop()
        drag(canvas, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 100, y: 60))
        canvas.perform(.copy)
        guard case let .finish(.copy, _, rect, _, _)? = events.last else { return XCTFail("No finish") }
        XCTAssertEqual(rect, CGRect(x: 0, y: 0, width: 100, height: 60))
        canvas.onEvent?(.back)
        XCTAssertEqual(events.last, .back)
    }
}
