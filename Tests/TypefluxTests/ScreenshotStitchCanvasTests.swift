import CoreGraphics
import Foundation
@testable import Typeflux
import XCTest

/// The canvas sized by hand: typed or dragged, larger and smaller than the images, undone and exported.
@MainActor
final class ScreenshotStitchCanvasTests: XCTestCase {
    private typealias Canvas = ScreenshotStitchCanvas

    /// Two 100-pixel-wide images: the automatic canvas is 292 × 524 pixels at 2×.
    private func makeModel(_ count: Int = 2) -> ScreenshotStitchModel {
        let defaults = UserDefaults(suiteName: "stitch-canvas-\(UUID().uuidString)")!
        let model = ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults))
        model.update { $0.frame.background = .white; $0.frame.shadow = 0 }
        model.insert((0 ..< count).map { index in
            .make(ScreenshotLoadedImage(image: ScreenCaptureTestSupport.image(width: 100, height: index == 0 ? 200 : 100,
                                                                              gray: 0.2), scale: 2))
        })
        return model
    }

    private func handle(_ horizontal: Int, _ vertical: Int) -> Canvas.Handle {
        .init(horizontal: horizontal, vertical: vertical)
    }

    func testHandlesMoveOnlyTheirSidesWithinTheLimits() {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 200)
        let delta = CGSize(width: 10, height: 20)
        XCTAssertEqual(handle(1, 0).dragging(rect, by: delta, maximum: 1000), CGRect(x: 0, y: 0, width: 310, height: 200))
        XCTAssertEqual(handle(0, -1).dragging(rect, by: delta, maximum: 1000),
                       CGRect(x: 0, y: 20, width: 300, height: 180))
        XCTAssertEqual(handle(-1, 1).dragging(rect, by: delta, maximum: 1000),
                       CGRect(x: 10, y: 0, width: 290, height: 220))
        XCTAssertEqual(handle(-1, 0).dragging(rect, by: CGSize(width: 900, height: 0), maximum: 1000),
                       CGRect(x: 300 - Canvas.minimumSide, y: 0, width: Canvas.minimumSide, height: 200))
        XCTAssertEqual(handle(1, 1).dragging(rect, by: CGSize(width: 9000, height: 0), maximum: 1000).width, 1000)
        // With ⇧ a corner keeps the proportions and an edge still moves alone.
        XCTAssertEqual(handle(1, 1).dragging(rect, by: CGSize(width: 150, height: 10), maximum: 1000, keepsRatio: true),
                       CGRect(x: 0, y: 0, width: 450, height: 300))
        XCTAssertEqual(handle(-1, -1).dragging(rect, by: CGSize(width: 150, height: 100), maximum: 1000,
                                               keepsRatio: true), CGRect(x: 150, y: 100, width: 150, height: 100))
        XCTAssertEqual(handle(1, 1).dragging(rect, by: CGSize(width: 9000, height: 0), maximum: 600, keepsRatio: true)
            .size, CGSize(width: 600, height: 400), "The limit keeps them too")
        XCTAssertEqual(handle(1, 1).dragging(rect, by: CGSize(width: -900, height: -900), maximum: 600,
                                             keepsRatio: true).size, CGSize(width: 96, height: Canvas.minimumSide))
        XCTAssertEqual(handle(1, 0).dragging(rect, by: delta, maximum: 1000, keepsRatio: true).height, 200)
        XCTAssertEqual(Canvas.Handle.all.count, 8)
        XCTAssertEqual(Canvas.Handle.all.filter(\.isCorner).count, 4)
        XCTAssertEqual(handle(1, 0).point(on: rect), CGPoint(x: 300, y: 100))
        XCTAssertEqual(handle(-1, 1).point(on: rect), CGPoint(x: 0, y: 200))
        XCTAssertEqual(ScreenshotStitchCanvasFrame.cursor(for: handle(1, 1)), .crosshair)
        XCTAssertEqual(ScreenshotStitchCanvasFrame.cursor(for: handle(1, 0)), .resizeLeftRight)
        XCTAssertEqual(ScreenshotStitchCanvasFrame.cursor(for: handle(0, 1)), .resizeUpDown)
        XCTAssertEqual(Canvas.clamped(.nan, maximum: 100), Canvas.minimumSide)
        // Points on screen become output pixels.
        let drag = ScreenshotStitchCanvasFrame.Drag(handle: handle(1, 0), start: rect, maximum: 1000, pointsPerPixel: 0.5)
        XCTAssertEqual(drag.rect(after: delta).width, 320)
        let base = CGSize(width: 291, height: 524), dragged = CGRect(x: -17, y: 33, width: 400, height: 111)
        XCTAssertEqual(Canvas.covering(dragged, in: base).rect(in: base), dragged)
    }

    func testATypedSizeKeepsTheImagesAndCentersThem() async throws {
        let model = makeModel()
        await model.settle()
        XCTAssertEqual(model.canvasRect, CGRect(x: 0, y: 0, width: 292, height: 524))
        let before = try XCTUnwrap(model.unreducedFrame(for: model.items[0].id))
        model.canvasDraft.width = "492"
        model.commitCanvasDraft()
        XCTAssertEqual(model.canvasDraft, .init())
        await model.settle()
        XCTAssertEqual(model.canvasRect, CGRect(x: -100, y: 0, width: 492, height: 524))
        XCTAssertEqual(model.unreducedFrame(for: model.items[0].id), before, "The images do not move or scale")
        let preview = try XCTUnwrap(model.preview)
        XCTAssertEqual(preview.outputSize, CGSize(width: 492, height: 524))
        XCTAssertEqual(preview.frames[0].midX, 246, accuracy: 0.5)
        XCTAssertFalse(preview.cutsImages)
        let export = await model.export()
        XCTAssertEqual(export?.image.width, 492)
        XCTAssertEqual(export?.image.height, 524)

        // The margin no longer sizes the canvas; an empty or unchanged field does nothing.
        model.canvasDraft = .init(width: "", height: "524")
        model.commitCanvasDraft()
        XCTAssertEqual(model.canvas?.size, CGSize(width: 492, height: 524))
        model.setCanvasSize(width: 1, height: 9_999_999)
        XCTAssertEqual(model.canvas?.size, CGSize(width: Canvas.minimumSide, height: model.maximumCanvasSide))
        model.fitCanvas()
        XCTAssertNil(model.canvas)
        model.undo()
        XCTAssertNotNil(model.canvas)
        model.reset()
        XCTAssertNil(model.canvas)
        await model.settle()
    }

    func testDraggingShowsWhatFallsOutsideAndUndoesOnce() async throws {
        let model = makeModel()
        await model.settle()
        let full = model.canvasRect
        model.beginCanvasAdjustment()
        for step in 1 ... 5 {
            model.setCanvasRect(CGRect(x: 0, y: 0, width: full.width, height: full.height - CGFloat(step) * 50))
        }
        await model.settle()
        let dragged = try XCTUnwrap(model.preview)
        XCTAssertTrue(dragged.isAdjusting)
        XCTAssertTrue(dragged.cutsImages)
        XCTAssertGreaterThan(dragged.extent.height, dragged.canvasRect.height, "The cut part is still shown")
        XCTAssertEqual(dragged.outputSize, CGSize(width: 292, height: 274))
        model.endCanvasAdjustment()
        await model.settle()
        let released = try XCTUnwrap(model.preview)
        XCTAssertFalse(released.isAdjusting)
        XCTAssertEqual(released.extent, released.canvasRect)
        XCTAssertEqual(released.image.height, 274)
        let export = await model.export()
        XCTAssertEqual(export?.image.height, 274)
        model.undo()
        XCTAssertNil(model.canvas, "One drag is one step")
        model.redo()
        XCTAssertEqual(model.canvasRect.height, 274)
        model.update { $0.arrangement = .horizontal }
        XCTAssertEqual(model.canvas, .init(size: CGSize(width: 292, height: 274)), "The size stays, centered again")
        await model.settle()
    }

    func testAnImageStaysWithinReachOnASmallCanvas() async throws {
        let model = makeModel()
        model.setCanvasSize(width: 200, height: 200)
        let id = model.items[0].id, bounds = model.canvasRect
        let left = try XCTUnwrap(model.setManualFrame(id, frame: CGRect(x: -5000, y: -5000, width: 100, height: 200)))
        XCTAssertTrue(left.intersects(bounds))
        XCTAssertEqual(model.unreducedFrame(for: id), left)
        let right = try XCTUnwrap(model.setManualFrame(id, frame: CGRect(x: 5000, y: 5000, width: 100, height: 200)))
        XCTAssertTrue(right.intersects(bounds))
        await model.settle()
    }

    func testAnEmptyStripHasNoCanvas() {
        let model = makeModel(0)
        model.setCanvasSize(width: 500)
        model.setCanvasRect(CGRect(x: 0, y: 0, width: 500, height: 500))
        model.endCanvasAdjustment()
        XCTAssertNil(model.canvas)
        XCTAssertFalse(model.canUndo && model.isAdjustingCanvas)
    }

    func testOnlyTheCanvasIsFilledWhileItIsResized() throws {
        let piece = ScreenshotStitchRenderer.Piece(image: ScreenCaptureTestSupport.image(width: 100, height: 100, gray: 1),
                                                   trimTop: 0, trimBottom: 0)
        var settings = ScreenshotStitchSettings()
        settings.mode = .seamless
        settings.setBackgroundPreset(.white)
        let layout = ScreenshotStitchLayout(canvas: CGSize(width: 200, height: 100),
                                            frames: [CGRect(x: 0, y: 0, width: 100, height: 100)],
                                            reduction: 1, unreducedCanvas: CGSize(width: 200, height: 100))
        let image = try ScreenshotStitchRenderer.render([piece], layout: layout, settings: settings, scale: 1,
                                                        exportRect: CGRect(x: 50, y: 0, width: 100, height: 100))
        var pixels = [UInt8](repeating: 0, count: 200 * 100 * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: 200, height: 100, bitsPerComponent: 8,
                                              bytesPerRow: 800, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 100))
        func pixel(_ column: Int) -> (red: UInt8, alpha: UInt8) {
            (pixels[50 * 800 + column * 4], pixels[50 * 800 + column * 4 + 3])
        }
        XCTAssertEqual(Int(pixel(25).red), 128, accuracy: 12, "Outside, the image is dimmed")
        XCTAssertGreaterThan(pixel(75).red, 240)
        XCTAssertGreaterThan(pixel(125).red, 240, "The canvas has its background")
        XCTAssertEqual(pixel(175).alpha, 0, "Outside there is none")
    }

    func testArrangingKeepsWhatIsInTheStripAndUndoesOnce() async {
        let model = makeModel(0)
        let image = ScreenCaptureTestSupport.image(width: 50, height: 50)
        func load() -> ScreenshotStitchModel.Slot { .load { ScreenshotLoadedImage(image: image, scale: 2) } }
        model.undo()
        model.arrange([load(), load(), .load { nil }]) { XCTAssertEqual($0, 1) }
        XCTAssertEqual(model.pendingCount, 3)
        await model.settle()
        XCTAssertEqual(model.items.count, 2)
        let ids = model.items.map(\.id)
        model.setTrim(ids[1], top: 5, bottom: 0)
        model.selection = ids[0]
        model.arrange([.item(ids[1]), load()])
        await model.settle()
        XCTAssertEqual(model.items.first?.id, ids[1])
        XCTAssertEqual(model.items.first?.trimTop, 5)
        XCTAssertEqual(model.items.count, 2)
        XCTAssertNil(model.selection)
        model.undo()
        XCTAssertEqual(model.items.map(\.id), ids)
        let undo = model.canUndo
        model.arrange(ids.map { .item($0) })
        await model.settle()
        XCTAssertEqual(model.canUndo, undo, "The same images in the same order change nothing")
    }

    func testTheFirstImagesAreNotAnUndoStep() async {
        let defaults = UserDefaults(suiteName: "stitch-canvas-\(UUID().uuidString)")!
        let model = ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults))
        let image = ScreenCaptureTestSupport.image(width: 50, height: 50)
        model.arrange([.load { ScreenshotLoadedImage(image: image, scale: 2) }])
        await model.settle()
        XCTAssertEqual(model.items.count, 1)
        XCTAssertFalse(model.canUndo)
    }

    func testTheSizeOfASidewaysPhotoIsUpright() throws {
        let url = ClipboardTestSupport.temporaryDirectory("StitchPixelSize").appendingPathComponent("photo.jpg")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, ScreenCaptureTestSupport.image(width: 80, height: 40),
                                   [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertEqual(ScreenshotImageLoader.pixelSize(of: url), CGSize(width: 40, height: 80))
        XCTAssertNil(ScreenshotImageLoader.pixelSize(of: url.appendingPathExtension("missing")))
    }
}
