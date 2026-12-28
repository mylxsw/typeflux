import AppKit
@testable import Typeflux
import XCTest

@MainActor
final class ScreenshotLongImageEditorTests: XCTestCase {
    private typealias Key = ScreenshotOverlayView.Key

    private final class Measurer: ScreenshotTextHeightMeasuring {
        var height: CGFloat? = 30
        private(set) var measured: [CGSize] = []

        func geometry(in image: CGImage) async throws -> ScreenshotTextGeometry {
            measured.append(CGSize(width: image.width, height: image.height))
            return .init(lines: [], height: height)
        }
    }

    /// A 2× long image of 300 × 2000 points.
    private func makeCanvas(width: Int = 600, height: Int = 4000, measurer: Measurer? = nil)
        -> (ScreenshotLongImageCanvas, () -> [ScreenshotLongImageCanvas.Event]) {
        let canvas = ScreenshotLongImageCanvas(image: ScreenCaptureTestSupport.image(width: width, height: height),
                                               scale: 2, textMeasurer: measurer)
        var events: [ScreenshotLongImageCanvas.Event] = []
        canvas.onEvent = { events.append($0) }
        return (canvas, { events })
    }

    private func drag(_ canvas: ScreenshotLongImageCanvas, from start: CGPoint, to end: CGPoint) {
        canvas.mouseDown(at: start, clickCount: 1)
        canvas.mouseDragged(to: end)
        canvas.mouseUp(at: end)
    }

    // MARK: Editor view

    func testTheEditorShowsTheImageFittedToItsWidth() throws {
        let controller = ScreenshotLongImageEditorController(primaryDisplayHeight: { 700 })
        var events: [ScreenshotOverlayEvent] = []
        let display = ScreenSnapshot.Display(id: 4, frame: CGRect(x: 0, y: 0, width: 1000, height: 3000), scale: 2,
                                             image: ScreenCaptureTestSupport.image(width: 2000, height: 6000))
        controller.present(display, on: CGRect(x: 0, y: 0, width: 900, height: 700)) { events.append($0) }
        defer { controller.dismiss() }

        let view = try XCTUnwrap(controller.editorView)
        let panel = try XCTUnwrap(controller.panel)
        XCTAssertTrue(controller.isPresented)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertEqual(panel.frame, CGRect(x: 0, y: 0, width: 900, height: 700))
        let scrollFrame = ScreenshotLongImageEditorView.scrollFrame(in: view.bounds)
        XCTAssertEqual(view.scrollView.frame, scrollFrame)
        XCTAssertEqual(view.minimap.frame.minX, scrollFrame.maxX + ScreenshotLongImageEditorView.gap)
        // 1000 points wide in a narrower view: shrunk to the width.
        XCTAssertEqual(view.scrollView.magnification, view.fittingMagnification, accuracy: 0.001)
        XCTAssertLessThan(view.fittingMagnification, 1)
        XCTAssertEqual(view.canvas.visibleRect.minY, 0, accuracy: 1, "Starts at the top")
        XCTAssertEqual(view.canvas.visibleRect.width, 1000, accuracy: 2)
        XCTAssertNotNil(view.toolbar)
        XCTAssertGreaterThanOrEqual(view.toolbar?.frame.minY ?? 0, scrollFrame.maxY - ScreenshotOverlayView.toolbarShadowInset)

        // The More menu is taller than the room under the image: the toolbar moves up to show all of it.
        let closed = try XCTUnwrap(view.toolbar?.frame)
        view.canvas.perform(.toggleMoreMenu)
        XCTAssertTrue(view.canvas.toolbarState.showsMoreMenu)
        let opened = try XCTUnwrap(view.toolbar?.frame)
        XCTAssertGreaterThan(opened.height, closed.height)
        XCTAssertLessThanOrEqual(opened.maxY, view.bounds.maxY + 0.5, "The menu stays on the display")
        view.canvas.perform(.toggleMoreMenu)
        XCTAssertEqual(view.toolbar?.frame, closed, "Closing it puts the toolbar back under the image")

        view.canvas.handleKeyDown(Key.escape, modifiers: [])
        view.canvas.handleKeyDown(Key.keyS, modifiers: .command)
        XCTAssertEqual(events, [.cancelled, .finish(.save, displayID: 4, rect: display.frame, annotations: [])])
    }

    func testTheToolbarStaysOnTheDisplay() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let image = CGRect(x: 48, y: 54, width: 800, height: 650)
        let inset = ScreenshotOverlayView.toolbarShadowInset
        let short = ScreenshotLongImageEditorView.toolbarFrame(size: CGSize(width: 600, height: 80), under: image,
                                                               in: bounds)
        XCTAssertEqual(short, CGRect(x: 200, y: image.maxY + ScreenshotLongImageEditorView.gap - inset,
                                     width: 600, height: 80), "Centered under the image")
        let tall = ScreenshotLongImageEditorView.toolbarFrame(size: CGSize(width: 600, height: 300), under: image,
                                                              in: bounds)
        XCTAssertEqual(tall.maxY, bounds.maxY, "Moved up just enough")
        let huge = ScreenshotLongImageEditorView.toolbarFrame(size: CGSize(width: 600, height: 900), under: image,
                                                              in: bounds)
        XCTAssertEqual(huge.minY, bounds.minY, "Never above the display")
    }

    func testHorizontalLongImageCanBeNavigatedAndSavedInFull() throws {
        let controller = ScreenshotLongImageEditorController(primaryDisplayHeight: { 700 })
        var events: [ScreenshotOverlayEvent] = []
        let display = ScreenSnapshot.Display(id: 4, frame: CGRect(x: 0, y: 0, width: 2000, height: 200), scale: 2,
                                             image: ScreenCaptureTestSupport.image(width: 4000, height: 400))
        controller.present(display, on: CGRect(x: 0, y: 0, width: 900, height: 700)) { events.append($0) }
        defer { controller.dismiss() }
        let view = try XCTUnwrap(controller.editorView)
        XCTAssertTrue(view.scrollView.hasHorizontalScroller)
        view.scrollView.setMagnification(1, centeredAt: CGPoint(x: 0, y: 100))
        let before = view.canvas.visibleRect.maxX
        view.show(centeredAt: CGPoint(x: 1800, y: 100))
        XCTAssertGreaterThan(view.canvas.visibleRect.maxX, before)
        XCTAssertLessThanOrEqual(view.canvas.visibleRect.maxX, 2000)
        XCTAssertEqual(view.minimap.viewport, view.canvas.visibleRect)
        view.canvas.handleKeyDown(Key.keyS, modifiers: .command)
        XCTAssertEqual(events, [.finish(.save, displayID: 4, rect: display.frame, annotations: [])])
    }

    func testZoomStepsAndLimits() throws {
        let controller = ScreenshotLongImageEditorController(primaryDisplayHeight: { 700 })
        let display = ScreenSnapshot.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 3000), scale: 1,
                                             image: ScreenCaptureTestSupport.image(width: 200, height: 3000))
        controller.present(display, on: CGRect(x: 0, y: 0, width: 900, height: 700)) { _ in }
        defer { controller.dismiss() }
        let view = try XCTUnwrap(controller.editorView)

        XCTAssertEqual(view.fittingMagnification, 1, "A narrow image is not enlarged")
        XCTAssertEqual(view.scrollView.magnification, 1, accuracy: 0.001)
        view.canvas.handleKeyDown(24, modifiers: .command, characters: "=")
        XCTAssertEqual(view.scrollView.magnification, 1.25, accuracy: 0.001)
        for _ in 0 ..< 20 { view.zoom(1) }
        XCTAssertEqual(view.scrollView.magnification, ScreenshotLongImageEditorView.maxMagnification, accuracy: 0.001)
        for _ in 0 ..< 40 { view.zoom(-1) }
        XCTAssertEqual(view.scrollView.magnification, view.minimumMagnification, accuracy: 0.001)
        XCTAssertLessThan(view.minimumMagnification, 0.25, "Out far enough to see the whole image")
        view.zoom(0)
        XCTAssertEqual(view.scrollView.magnification, 1, accuracy: 0.001)
    }

    func testTheEditorDrawsMarksAsTheUserDragsPastTheEdge() throws {
        let controller = ScreenshotLongImageEditorController(primaryDisplayHeight: { 700 })
        let display = ScreenSnapshot.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 4000), scale: 1,
                                             image: ScreenCaptureTestSupport.image(width: 400, height: 4000))
        controller.present(display, on: CGRect(x: 0, y: 0, width: 900, height: 700)) { _ in }
        defer { controller.dismiss() }
        let canvas = try XCTUnwrap(controller.editorView).canvas
        let bottom = canvas.visibleRect.maxY

        canvas.handleKeyDown(ScreenshotAnnotationTool.pen.keyCode, modifiers: [])
        canvas.mouseDown(at: CGPoint(x: 100, y: bottom - 20), clickCount: 1)
        canvas.mouseDragged(to: CGPoint(x: 100, y: bottom + 100))
        canvas.mouseUp(at: CGPoint(x: 100, y: bottom + 100))

        XCTAssertGreaterThan(canvas.visibleRect.maxY, bottom, "Scrolled along")
        XCTAssertEqual(canvas.editor.document.annotations.count, 1)
        // Releasing outside a drag does nothing.
        canvas.mouseDragged(to: .zero)
        canvas.mouseUp(at: .zero)
        XCTAssertEqual(canvas.editor.document.annotations.count, 1)
    }

    func testPresentingAgainReplacesTheEditor() throws {
        let controller = ScreenshotLongImageEditorController(primaryDisplayHeight: { 700 })
        let display = ScreenSnapshot.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 400), scale: 1,
                                             image: ScreenCaptureTestSupport.image(width: 100, height: 400))
        controller.present(display, on: CGRect(x: 0, y: 0, width: 900, height: 700)) { _ in }
        let first = try XCTUnwrap(controller.panel)
        controller.present(display, on: CGRect(x: 0, y: 0, width: 900, height: 700)) { _ in }

        XCTAssertFalse(first.isVisible)
        XCTAssertTrue(try XCTUnwrap(controller.panel).isVisible)
        controller.dismiss()
        XCTAssertFalse(controller.isPresented)
        XCTAssertNil(controller.editorView)
        controller.dismiss()
    }

    // MARK: Minimap and clip view

    func testMinimapGeometry() {
        let bounds = CGRect(x: 0, y: 0, width: 72, height: 412)
        let size = CGSize(width: 600, height: 6000)
        let frame = ScreenshotLongImageMinimapView.imageFrame(imageSize: size, in: bounds)
        // Limited by the height: 400 tall, 40 wide, centered.
        XCTAssertEqual(frame, CGRect(x: 16, y: 6, width: 40, height: 400))
        XCTAssertEqual(ScreenshotLongImageMinimapView.imagePoint(for: CGPoint(x: 36, y: 206), imageSize: size,
                                                                in: bounds), CGPoint(x: 300, y: 3000))
        XCTAssertEqual(ScreenshotLongImageMinimapView.imagePoint(for: CGPoint(x: -5, y: 900), imageSize: size,
                                                                in: bounds), CGPoint(x: 0, y: 6000))
        XCTAssertEqual(ScreenshotLongImageMinimapView.viewportFrame(visible: CGRect(x: 0, y: 1500, width: 600, height: 600),
                                                                   imageSize: size, in: bounds),
                       CGRect(x: 16, y: 106, width: 40, height: 40))
        XCTAssertEqual(ScreenshotLongImageMinimapView.imageFrame(imageSize: .zero, in: bounds), .zero)
        XCTAssertNil(ScreenshotLongImageMinimapView.imagePoint(for: .zero, imageSize: .zero, in: bounds))
        XCTAssertEqual(ScreenshotLongImageMinimapView.viewportFrame(visible: CGRect(x: 0, y: 9000, width: 10, height: 10),
                                                                   imageSize: size, in: bounds), .zero)
        // A short, wide image is limited by the width.
        XCTAssertEqual(ScreenshotLongImageMinimapView.imageFrame(imageSize: CGSize(width: 600, height: 60), in: bounds),
                       CGRect(x: 6, y: 6, width: 60, height: 6))
    }
}
