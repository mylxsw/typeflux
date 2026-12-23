import CoreGraphics
@testable import Typeflux
import XCTest

/// The stitch panel's model: adding and ordering images, cuts, undo, overlaps, the preview and the export.
@MainActor
final class ScreenshotStitchModelTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "stitch-model-\(UUID().uuidString)")
    }

    private func makeModel() -> ScreenshotStitchModel {
        ScreenshotStitchModel(store: ScreenshotStitchSettingsStore(defaults: defaults))
    }

    private func loaded(_ width: Int = 100, _ height: Int = 200, gray: CGFloat = 0.5, scale: CGFloat = 2,
                        url: URL? = nil) -> ScreenshotLoadedImage {
        ScreenshotLoadedImage(image: ScreenCaptureTestSupport.image(width: width, height: height, gray: gray),
                              scale: scale, url: url, type: .png)
    }

    func testAddingPreparesImagesOffTheMainThreadAndRendersAPreview() async throws {
        let model = makeModel()
        XCTAssertTrue(model.isEmpty)
        XCTAssertFalse(model.canExport)
        XCTAssertEqual(model.add([loaded(), loaded(100, 100)]), 2)
        XCTAssertEqual(model.pendingCount, 2)
        XCTAssertFalse(model.canExport)
        await model.settle()
        XCTAssertEqual(model.items.count, 2)
        XCTAssertEqual(model.pendingCount, 0)
        XCTAssertTrue(model.canExport)
        let preview = try XCTUnwrap(model.preview)
        XCTAssertEqual(preview.ids, model.items.map(\.id))
        XCTAssertEqual(preview.frames.count, 2)
        // Gap mode at 2×: 16 pt spacing and 48 pt padding around 100-pixel-wide images.
        XCTAssertEqual(preview.outputSize, CGSize(width: 100 + 192, height: 300 + 32 + 192))
        XCTAssertFalse(preview.isReduced)
        XCTAssertNotNil(model.lastRenderDuration)
        // Small images are not scaled up for the strip.
        XCTAssertEqual(model.items[0].thumbnail.height, 200)
    }

    func testCapacityIsLimited() async {
        let model = makeModel()
        let images = Array(repeating: loaded(10, 10), count: ScreenshotStitchModel.maxItems + 3)
        XCTAssertEqual(model.add(images), ScreenshotStitchModel.maxItems)
        XCTAssertEqual(model.remainingCapacity, 0)
        XCTAssertEqual(model.add([loaded()]), 0)
        await model.settle()
        XCTAssertEqual(model.items.count, ScreenshotStitchModel.maxItems)
        model.insert([ScreenshotStitchModel.Item.make(loaded())])
        XCTAssertEqual(model.items.count, ScreenshotStitchModel.maxItems)
    }

    func testReorderRemoveAndUndoRedo() async {
        let model = makeModel()
        model.insert([loaded(gray: 0.1), loaded(gray: 0.2), loaded(gray: 0.3)].map { ScreenshotStitchModel.Item.make($0) })
        let ids = model.items.map(\.id)
        model.move(from: 0, to: 2)
        XCTAssertEqual(model.items.map(\.id), [ids[1], ids[2], ids[0]])
        model.move(from: 1, to: 99)
        XCTAssertEqual(model.items.map(\.id), [ids[1], ids[0], ids[2]])
        model.move(from: 5, to: 0)
        model.move(from: 1, to: 1)
        model.selection = ids[0]
        model.removeSelected()
        XCTAssertNil(model.selection)
        XCTAssertEqual(model.items.map(\.id), [ids[1], ids[2]])
        model.remove(UUID())
        XCTAssertTrue(model.canUndo)

        model.undo()
        XCTAssertEqual(model.items.map(\.id), [ids[1], ids[0], ids[2]])
        model.undo()
        model.undo()
        XCTAssertEqual(model.items.map(\.id), ids)
        model.undo() // the insert
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertFalse(model.canUndo)
        model.undo()
        model.redo()
        model.redo()
        XCTAssertEqual(model.items.map(\.id), [ids[1], ids[2], ids[0]])
        XCTAssertTrue(model.canRedo)
        model.update { $0.mode = .seamless }
        XCTAssertFalse(model.canRedo, "A new change drops the redo history")
        model.redo()
        await model.settle()
    }

    func testSliderDragsUndoAsOneStepAndSettingsAreRemembered() async {
        let model = makeModel()
        model.update(key: "spacing") { $0.spacing = 20 }
        model.update(key: "spacing") { $0.spacing = 30 }
        model.update(key: "spacing") { $0.spacing = 40 }
        model.update(key: "padding") { $0.frame.padding = 10 }
        model.update { $0.spacing = 40 } // no change: no step
        XCTAssertEqual(model.settings.spacing, 40)
        model.undo()
        XCTAssertEqual(model.settings.frame.padding, ScreenshotBeautification().padding)
        XCTAssertEqual(model.settings.spacing, 40)
        model.undo()
        XCTAssertEqual(model.settings.spacing, 16)
        XCTAssertFalse(model.canUndo)
        model.redo()
        XCTAssertEqual(ScreenshotStitchSettingsStore(defaults: defaults).load().spacing, 40)
        // Normalized on the way in.
        model.update { $0.columns = 50 }
        XCTAssertEqual(model.settings.columns, 6)
        XCTAssertEqual(makeModel().settings.columns, 6, "A new stitch starts from the last settings")
        await model.settle()
    }

    func testTrimsAreClampedAndResetClearsThem() async {
        let model = makeModel()
        model.insert([ScreenshotStitchModel.Item.make(loaded(100, 200))])
        let id = model.items[0].id
        model.setTrim(id, top: 20, bottom: 30)
        model.setTrim(id, top: 25, bottom: 30)
        XCTAssertEqual(model.trims().first?.top, 25)
        model.undo()
        XCTAssertEqual(model.trims().first?.top, 0, "One drag of an edge is one step")
        model.setTrim(id, top: 500, bottom: 500)
        XCTAssertEqual(model.items[0].trimTop, 199)
        XCTAssertEqual(model.items[0].trimBottom, 0)
        model.setTrim(UUID(), top: 1, bottom: 1)
        model.update { $0.mode = .seamless }
        model.reset()
        XCTAssertEqual(model.items[0].trimTop, 0)
        XCTAssertEqual(model.settings, ScreenshotStitchSettings())
        await model.settle()
    }

    func testManualPlacementsResizeTheResultAndFollowUndoRedo() async throws {
        let model = makeModel()
        model.update { $0.mode = .seamless }
        model.insert([loaded(100, 100), loaded(100, 100)].map { ScreenshotStitchModel.Item.make($0) })
        await model.settle()
        let ids = model.items.map(\.id)
        XCTAssertEqual(model.unreducedFrame(for: ids[0]), CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(model.unreducedFrame(for: ids[1]), CGRect(x: 0, y: 100, width: 100, height: 100))
        XCTAssertEqual(model.preview?.unreducedOutputSize, CGSize(width: 100, height: 200))

        let first = try XCTUnwrap(model.setManualFrame(ids[0], frame: CGRect(x: 120, y: 30, width: 150, height: 90)))
        XCTAssertEqual(first, CGRect(x: 120, y: 30, width: 150, height: 90))
        XCTAssertEqual(model.manualFrame(for: ids[0]), first)
        XCTAssertEqual(model.unreducedFrame(for: ids[0]), first)
        XCTAssertEqual(model.setManualFrame(ids[0], frame: CGRect(x: 130, y: 30, width: 150, height: 90))?.minX, 130)
        await model.settle()
        let preview = try XCTUnwrap(model.preview)
        XCTAssertEqual(preview.unreducedOutputSize, CGSize(width: 280, height: 200))
        XCTAssertEqual(preview.outputSize, CGSize(width: 280, height: 200))
        XCTAssertEqual(preview.frames[0], CGRect(x: 130, y: 30, width: 150, height: 90))
        XCTAssertEqual(CGFloat(preview.image.width), preview.outputSize.width)
        let result = await model.export()
        let exported = try XCTUnwrap(result)
        XCTAssertEqual(exported.image.width, 280)
        XCTAssertEqual(exported.image.height, 200)

        // One drag of one image is one undo step; moving another image starts a new one.
        model.setManualFrame(ids[1], frame: CGRect(x: 20, y: 250, width: 100, height: 100))
        model.undo()
        XCTAssertNil(model.manualFrame(for: ids[1]))
        XCTAssertEqual(model.manualFrame(for: ids[0])?.minX, 130)
        model.undo()
        XCTAssertTrue(model.placements.isEmpty)
        model.redo()
        XCTAssertEqual(model.manualFrame(for: ids[0]), CGRect(x: 130, y: 30, width: 150, height: 90))
        await model.settle()
    }

    func testPlacementsSurviveBackgroundChangesAndClearWhenTheLayoutChanges() async {
        let model = makeModel()
        model.insert([loaded(100, 100), loaded(100, 100)].map { ScreenshotStitchModel.Item.make($0) })
        await model.settle()
        let ids = model.items.map(\.id)
        model.setManualFrame(ids[0], frame: CGRect(x: 40, y: 50, width: 100, height: 100))
        model.update { $0.setBackgroundPreset(.ocean) }
        model.update { $0.setCustomBackground(.init(red: 0.2, green: 0.3, blue: 0.4)) }
        XCTAssertEqual(model.manualFrame(for: ids[0])?.minX, 40)
        model.update { $0.frame.shadow = 0 }
        XCTAssertNotNil(model.manualFrame(for: ids[0]))
        model.update { $0.spacing = 24 }
        XCTAssertTrue(model.placements.isEmpty)
        model.setManualFrame(ids[0], frame: CGRect(x: 40, y: 50, width: 100, height: 100))
        model.update { $0.mode = .seamless }
        XCTAssertTrue(model.placements.isEmpty)
        model.setManualFrame(ids[0], frame: CGRect(x: 40, y: 50, width: 100, height: 100))
        model.reset()
        XCTAssertTrue(model.placements.isEmpty)
        // Clamping and bad input.
        XCTAssertNil(model.setManualFrame(UUID(), frame: CGRect(x: 0, y: 0, width: 10, height: 10)))
        XCTAssertNil(model.setManualFrame(ids[0], frame: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)))
        XCTAssertEqual(model.setManualFrame(ids[0], frame: CGRect(x: -5, y: -6, width: 0, height: -1)),
                       CGRect(x: 0, y: 0, width: 1, height: 1))
        model.remove(ids[0])
        XCTAssertNil(model.manualFrame(for: ids[0]))
        await model.settle()
    }

    func testPreviewMatchesTheExportAtASmallerSize() async throws {
        let model = makeModel()
        model.update { $0.mode = .seamless }
        model.insert([loaded(1000, 3000), loaded(1000, 3000)].map { ScreenshotStitchModel.Item.make($0) })
        await model.settle()
        let preview = try XCTUnwrap(model.preview)
        XCTAssertEqual(preview.outputSize, CGSize(width: 1000, height: 6000))
        XCTAssertEqual(CGFloat(preview.image.height), ScreenshotStitchModel.previewMaxDimension)
        XCTAssertEqual(preview.frames[1].minY, 800, accuracy: 1)
        let result = await model.export()
        let exported = try XCTUnwrap(result)
        XCTAssertEqual(exported.image.height, 6000)
        XCTAssertEqual(exported.scale, 2)
        XCTAssertFalse(model.isExporting)
    }

    func testOverlapsAreFoundInTheBackgroundAndCutInSeamlessMode() async throws {
        let model = makeModel()
        let page = ScrollCaptureFixtures.page(width: 96, height: 1600, header: 30, footer: 20, seed: 11)
        let images = [0, 300].map {
            ScreenshotLoadedImage(image: page.frameImage(offset: $0, scrollingHeight: 400), scale: 1, url: nil, type: nil)
        }
        model.insert(images.map { ScreenshotStitchModel.Item.make($0) })
        XCTAssertNil(model.overlapSummary, "Gap mode keeps every image whole")
        model.update { $0.mode = .seamless }
        await model.settle()
        XCTAssertEqual(model.overlapSummary, .removed(seams: 1, rows: 150))
        XCTAssertEqual(model.trims()[0].top, 0)
        XCTAssertEqual(model.trims()[1].bottom, 0)
        XCTAssertEqual(model.trims()[0].bottom + model.trims()[1].top, 150)
        XCTAssertEqual(model.preview?.outputSize.height, 750)
        // A hand-made cut larger than the overlap wins.
        model.setTrim(model.items[1].id, top: 200, bottom: 0)
        XCTAssertEqual(model.trims()[1].top, 200)
        model.update { $0.removesOverlap = false }
        XCTAssertEqual(model.overlapSummary, .off)
        XCTAssertEqual(model.trims().map(\.bottom), [0, 0])
        model.update { $0.removesOverlap = true; $0.arrangement = .horizontal }
        XCTAssertNil(model.overlapSummary)
        await model.settle()
    }

    func testUnrelatedImagesReportNoRepeats() async {
        let model = makeModel()
        model.update { $0.mode = .seamless }
        model.insert([loaded(96, 400, gray: 0.2), loaded(96, 400, gray: 0.8)].map { ScreenshotStitchModel.Item.make($0) })
        XCTAssertEqual(model.overlapSummary, .checking)
        await model.settle()
        XCTAssertEqual(model.overlapSummary, .noRepeats)
    }

    func testClipboardImagesAreFoundByFile() async {
        let model = makeModel()
        let url = URL(fileURLWithPath: "/tmp/clip.png")
        model.insert([ScreenshotStitchModel.Item.make(loaded(url: url)), ScreenshotStitchModel.Item.make(loaded())])
        XCTAssertTrue(model.contains(URL(fileURLWithPath: "/tmp/./clip.png")))
        model.selection = model.items[0].id
        model.remove(url: url)
        XCTAssertFalse(model.contains(url))
        XCTAssertNil(model.selection)
        XCTAssertEqual(model.items.count, 1)
        model.remove(url: url)
        await model.settle()
    }

    func testCancellingWorkDropsPendingImages() async {
        let model = makeModel()
        model.add([loaded()])
        model.cancelWork()
        XCTAssertEqual(model.pendingCount, 0)
        await model.settle()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(model.items.isEmpty)
        let exported = await model.export()
        XCTAssertNil(exported)
    }

    func testAPreviewOfTwentyPhoneScreenshotsIsQuick() async throws {
        let model = makeModel()
        let image = ScreenshotLoadedImage(image: ScreenCaptureTestSupport.image(width: 1170, height: 2532), scale: 3,
                                          url: nil, type: nil)
        let clock = ContinuousClock()
        var start = clock.now
        model.add(Array(repeating: image, count: ScreenshotStitchModel.maxItems))
        await model.settle()
        let added = clock.now - start
        XCTAssertEqual(model.items.count, 20)
        model.update { $0.arrangement = .grid; $0.columns = 5 }
        start = clock.now
        await model.settle()
        let render = try XCTUnwrap(model.lastRenderDuration)
        print("METRIC stitch_add_20x1170x2532_ms=\(ScreenshotStitchTests.milliseconds(added)) preview_render_ms=\(ScreenshotStitchTests.milliseconds(render))")
        XCTAssertLessThan(render, .milliseconds(500))
    }

    // MARK: Views

    func testPreviewGeometryHelpers() {
        let fitted = ScreenshotStitchPreview.fit(CGSize(width: 400, height: 200), in: CGRect(x: 0, y: 0, width: 200,
                                                                                            height: 200))
        XCTAssertEqual(fitted, CGRect(x: 0, y: 50, width: 200, height: 100))
        XCTAssertEqual(ScreenshotStitchPreview.fit(CGSize(width: 10, height: 10), in: CGRect(x: 0, y: 0, width: 100,
                                                                                            height: 100)),
                       CGRect(x: 45, y: 45, width: 10, height: 10), "Never enlarged")
        XCTAssertEqual(ScreenshotStitchPreview.fit(.zero, in: CGRect(x: 0, y: 0, width: 10, height: 10)), .zero)
        XCTAssertEqual(ScreenshotStitchPreview.map(CGRect(x: 10, y: 10, width: 20, height: 20), factor: 0.5,
                                                   in: fitted), CGRect(x: 5, y: 55, width: 10, height: 10))
        XCTAssertEqual(ScreenshotStitchPreview.infoText(outputSize: CGSize(width: 2000, height: 1000), previewWidth: 500),
                       "2000 × 1000 px · 25%")
        // Thumbnails sit four to a row, 64 points apart.
        func target(_ index: Int, _ x: CGFloat, _ y: CGFloat, count: Int = 4) -> Int {
            ScreenshotStitchView.thumbnailTarget(from: index, translation: CGSize(width: x, height: y), columns: 4,
                                                 count: count)
        }
        XCTAssertEqual(target(1, 70, 0), 2)
        XCTAssertEqual(target(1, -500, 0), 0, "Stays in its row")
        XCTAssertEqual(target(1, 500, 0), 3, "Stays in its row")
        XCTAssertEqual(target(1, 0, 64, count: 8), 5, "One row down")
        XCTAssertEqual(target(5, -64, -64, count: 8), 0, "Up and left")
        XCTAssertEqual(target(1, 0, 500, count: 6), 5, "Past the end lands last")
        XCTAssertEqual(target(1, 0, -500, count: 6), 1, "Never above the first row")
        XCTAssertEqual(ScreenshotStitchView.thumbnailTarget(from: 0, translation: CGSize(width: 64, height: 0),
                                                            columns: 0, count: 3), 0, "No columns means one")
        XCTAssertEqual(ScreenshotStitchView.size(for: CGSize(width: 3000, height: 3000)), ScreenshotStitchView.size)
        XCTAssertEqual(ScreenshotStitchView.size(for: CGSize(width: 500, height: 500)), CGSize(width: 860, height: 600))
        XCTAssertEqual(ScreenshotStitchView.size(for: CGSize(width: 1100, height: 760)), CGSize(width: 1052, height: 688))
    }

    func testDraggingAnEdgeTurnsPointsIntoRows() {
        let model = makeModel()
        model.insert([ScreenshotStitchModel.Item.make(loaded(100, 400))])
        let id = model.items[0].id
        model.setTrim(id, top: 40, bottom: 60)
        // 300 rows left, shown 150 points tall: two rows per point.
        let drag = ScreenshotStitchPreview.startTrim(id: id, height: 150, in: model)
        XCTAssertEqual(drag, .init(id: id, top: 40, bottom: 60, pointsPerRow: 0.5))
        XCTAssertTrue(drag.trims(after: 10, top: true) == (60, 60))
        XCTAssertTrue(drag.trims(after: -10, top: false) == (40, 80))
        XCTAssertTrue(drag.trims(after: 10, top: false) == (40, 40))
        let unknown = ScreenshotStitchPreview.startTrim(id: UUID(), height: 150, in: model)
        XCTAssertEqual(unknown.pointsPerRow, 1)
        XCTAssertTrue(ScreenshotStitchPreview.TrimDrag(id: id, top: 0, bottom: 0, pointsPerRow: 0)
            .trims(after: 1, top: true).top > 0, "A zero scale never divides by zero")
        // The label beside a dragged edge reads the rows cut from that side.
        XCTAssertEqual(ScreenshotStitchPreview.cutRows(id: id, top: true, in: model), 40)
        XCTAssertEqual(ScreenshotStitchPreview.cutRows(id: id, top: false, in: model), 60)
        XCTAssertEqual(ScreenshotStitchPreview.cutRows(id: UUID(), top: true, in: model), 0)
    }

    func testPlacementDragMovesAndResizesWithThePreviewZoom() {
        let start = CGRect(x: 10, y: 20, width: 100, height: 50)
        let id = UUID()
        let move = ScreenshotStitchPreview.PlacementDrag(id: id, kind: .move, startFrame: start,
                                                         currentFrame: start, pointsPerPixel: 0.5)
        XCTAssertEqual(move.frame(after: CGSize(width: 10, height: 5)),
                       CGRect(x: 30, y: 30, width: 100, height: 50))
        let resize = ScreenshotStitchPreview.PlacementDrag(id: id, kind: .resize, startFrame: start,
                                                           currentFrame: start, pointsPerPixel: 0.5)
        XCTAssertEqual(resize.frame(after: CGSize(width: 25, height: 0)),
                       CGRect(x: 10, y: 20, width: 150, height: 75))
        XCTAssertEqual(resize.frame(after: CGSize(width: -100, height: 0)),
                       CGRect(x: 10, y: 20, width: 5, height: 2.5))
        let fitted = CGRect(x: 10, y: 20, width: 135, height: 200)
        XCTAssertEqual(ScreenshotStitchPreview.mapPlacement(CGRect(x: 120, y: 30, width: 150, height: 90),
                                                            in: fitted, outputSize: CGSize(width: 270, height: 200)),
                       CGRect(x: 70, y: 35, width: 75, height: 45))
        XCTAssertEqual(ScreenshotStitchPreview.mapPlacement(start, in: .zero,
                                                            outputSize: CGSize(width: 100, height: 100)), .zero)
        let flat = ScreenshotStitchPreview.PlacementDrag(id: id, kind: .move, startFrame: start,
                                                         currentFrame: start, pointsPerPixel: 0)
        XCTAssertGreaterThan(flat.frame(after: CGSize(width: 1, height: 1)).minX, 9000,
                             "A zero zoom never divides by zero")
    }
}
