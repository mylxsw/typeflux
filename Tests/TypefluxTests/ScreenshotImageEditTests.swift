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
