import AppKit
import SwiftUI
@testable import Typeflux
import XCTest

/// The editing half of the overlay: tools, keys, toolbar and text, wired to the real view.
@MainActor
final class ScreenshotEditorOverlayTests: XCTestCase {
    private typealias Key = ScreenshotOverlayView.Key

    private final class Measurer: ScreenshotTextHeightMeasuring {
        var height: CGFloat?
        private(set) var measured: [CGSize] = []

        func geometry(in image: CGImage) async throws -> ScreenshotTextGeometry {
            measured.append(CGSize(width: image.width, height: image.height))
            return .init(lines: [], height: height)
        }
    }

    private func frame(_ view: ScreenshotOverlayView, from start: CGPoint, to end: CGPoint) {
        view.mouseDown(at: start, clickCount: 1)
        view.mouseDragged(to: end)
        view.mouseUp(at: end)
    }

    private func drag(_ view: ScreenshotOverlayView, from start: CGPoint, to end: CGPoint, shift: Bool = false) {
        view.mouseDown(at: start, clickCount: 1, shift: shift)
        view.mouseDragged(to: end, shift: shift)
        view.mouseUp(at: end, shift: shift)
    }

    func testControllerHandsOverAnnotationsInGlobalPoints() {
        let snapshot = ScreenSnapshot(displays: [
            .init(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 200, height: 100)),
            .init(id: 2, frame: CGRect(x: 200, y: 0, width: 300, height: 150), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 300, height: 150))
        ], windows: [])
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 150 }, pointerLocation: { .zero },
                                                     textMeasurer: Measurer())
        var events: [ScreenshotOverlayEvent] = []
        controller.present(snapshot) { events.append($0) }
        defer { controller.dismiss() }
        let view = controller.views[1]
        frame(view, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 110))
        view.handleKeyDown(ScreenshotAnnotationTool.counter.keyCode, modifiers: [])
        drag(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 50, y: 50))
        view.handleKeyDown(Key.keyS, modifiers: .command)

        guard case let .finish(.save, displayID, rect, annotations, _)? = events.last else { return XCTFail("No finish") }
        XCTAssertEqual(displayID, 2)
        XCTAssertEqual(rect, CGRect(x: 210, y: 10, width: 100, height: 100))
        XCTAssertEqual(annotations.map(\.kind), [.counter(center: CGPoint(x: 250, y: 50))])
    }

    func testAnotherDisplayCannotTakeTheRegionWhileOneIsMarkedUp() {
        let snapshot = ScreenSnapshot(displays: [
            .init(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 200, height: 100)),
            .init(id: 2, frame: CGRect(x: 200, y: 0, width: 300, height: 150), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 300, height: 150))
        ], windows: [])
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 150 }, pointerLocation: { .zero })
        controller.present(snapshot) { _ in }
        defer { controller.dismiss() }
        let (first, second) = (controller.views[0], controller.views[1])
        frame(first, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 90))
        first.handleKeyDown(ScreenshotAnnotationTool.rect.keyCode, modifiers: [])

        frame(second, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 90))
        second.selectAll()
        XCTAssertNil(second.selection.rect, "Ignored while the first display is marked up")
        XCTAssertEqual(first.selection.rect, CGRect(x: 10, y: 10, width: 100, height: 80))

        first.handleKeyDown(ScreenshotAnnotationTool.rect.keyCode, modifiers: [])
        frame(second, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 90))
        XCTAssertNotNil(second.selection.rect, "With the tool put down and nothing drawn, it can move")
        XCTAssertNil(first.selection.rect)
    }

    func testControllerStartsAScrollingCaptureInGlobalPoints() {
        let snapshot = ScreenSnapshot(displays: [
            .init(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 200, height: 100)),
            .init(id: 2, frame: CGRect(x: 200, y: 0, width: 300, height: 150), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 300, height: 150))
        ], windows: [])
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 150 }, pointerLocation: { .zero })
        var events: [ScreenshotOverlayEvent] = []
        controller.present(snapshot) { events.append($0) }
        defer { controller.dismiss() }

        controller.startScrollCapture()
        XCTAssertTrue(events.isEmpty, "No region yet")
        frame(controller.views[1], from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 60))
        controller.startScrollCapture()

        XCTAssertEqual(events.last, .scroll(displayID: 2, rect: CGRect(x: 210, y: 10, width: 100, height: 50)))
    }

}
