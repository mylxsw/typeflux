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

    func testRestoringUndoesOneImagesCutsAndPlacementInOneStep() {
        let model = makeModel()
        model.insert([ScreenshotStitchModel.Item.make(loaded(100, 400)), .make(loaded(100, 400))])
        let id = model.items[0].id
        XCTAssertFalse(model.isAdjusted(id))
        model.restore(id)
        model.setTrim(id, top: 40, bottom: 0)
        model.setTrim(model.items[1].id, top: 10, bottom: 0)
        XCTAssertTrue(model.isAdjusted(id))
        model.setManualFrame(id, frame: CGRect(x: 5, y: 5, width: 50, height: 180))
        model.restore(id)
        XCTAssertFalse(model.isAdjusted(id))
        XCTAssertEqual(model.items[1].trimTop, 10, "Other images keep their cuts")
        model.undo()
        XCTAssertEqual(model.items[0].trimTop, 40)
        XCTAssertNotNil(model.manualFrame(for: id))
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
}

extension ScreenshotStitchModelTests {
    func testMarksFollowTheirImageAndShareLayoutHistory() async throws {
        let model = makeModel()
        model.insert([loaded(), loaded()].map { ScreenshotStitchModel.Item.make($0) })
        await model.settle()
        let before = try XCTUnwrap(model.preview?.annotationGeometry)
        let image = try XCTUnwrap(before.images[1])
        let tip = CGPoint(x: image.visible.midX, y: image.visible.midY)
        let arrow = ScreenshotAnnotation(kind: .arrow(from: CGPoint(x: 0, y: 0), to: tip))
        let mark = ScreenshotStitchMark(arrow, in: before)
        XCTAssertEqual(mark.fragments.first?.owner, image.id)
        model.replaceMarks([mark], label: "screenshot.tool.arrow")
        model.update { $0.arrangement = .horizontal }
        await model.settle()
        let after = try XCTUnwrap(model.preview?.annotationGeometry)
        let moved = try XCTUnwrap(mark.project(in: after).first?.annotation)
        let movedImage = try XCTUnwrap(after.images.first { $0.id == image.id })
        XCTAssertEqual(ScreenshotStitchMark.reference(moved).x, movedImage.visible.midX, accuracy: 0.01)
        XCTAssertEqual(ScreenshotStitchMark.reference(moved).y, movedImage.visible.midY, accuracy: 0.01)

        model.remove(image.id)
        XCTAssertTrue(model.marks.isEmpty)
        model.undo()
        XCTAssertEqual(model.marks, [mark])
        model.undo()
        XCTAssertEqual(model.settings.arrangement, .vertical)
        XCTAssertEqual(model.undoLabel, "screenshot.tool.arrow")
        model.undo()
        XCTAssertTrue(model.marks.isEmpty)
        model.redo()
        XCTAssertEqual(model.marks, [mark])
        await model.settle()
    }

    func testCrossImageMosaicSurvivesReorderAndExportsBothFragments() async throws {
        let model = makeModel()
        model.insert([loaded(gray: 0.2), loaded(gray: 0.8)].map { ScreenshotStitchModel.Item.make($0) })
        model.update { $0.mode = .seamless; $0.removesOverlap = false }
        await model.settle()
        let original = try XCTUnwrap(model.preview?.annotationGeometry)
        let first = original.images[0].visible
        let box = CGRect(x: first.midX - 12, y: first.maxY - 12, width: 24, height: 24)
        let annotation = ScreenshotAnnotation(kind: .mosaic(.init(shape: .rect(box), effect: .solid)))
        let mark = ScreenshotStitchMark(annotation, in: original)
        XCTAssertEqual(mark.fragments.count, 2)
        model.replaceMarks([mark], label: "screenshot.tool.mosaic")
        model.move(from: 0, to: 1)
        await model.settle()
        let preview = try XCTUnwrap(model.preview)
        let rendered = await model.export()
        let output = try XCTUnwrap(rendered?.image)
        let projections = mark.project(in: preview.annotationGeometry)
        XCTAssertEqual(projections.count, 2)
        for projection in projections {
            let covered = projection.annotation.frame.intersection(try XCTUnwrap(projection.clip))
            XCTAssertFalse(covered.isEmpty)
            let pixel = CGPoint(x: covered.midX * preview.outputScale, y: covered.midY * preview.outputScale)
            let color = try XCTUnwrap(ScreenshotMagnifier.color(of: output, at: pixel))
            XCTAssertGreaterThan(color.red, color.green)
        }
    }

    func testTrimHidesAndRestoresAnImageMark() async throws {
        let model = makeModel()
        model.insert([ScreenshotStitchModel.Item.make(loaded())])
        await model.settle()
        let original = try XCTUnwrap(model.preview?.annotationGeometry)
        let frame = original.images[0].visible
        let counter = ScreenshotAnnotation(kind: .counter(center: CGPoint(x: frame.midX, y: frame.minY + 10)))
        let mark = ScreenshotStitchMark(counter, in: original)
        model.replaceMarks([mark], label: "screenshot.tool.counter")
        model.setTrim(model.items[0].id, top: 50, bottom: 0)
        await model.settle()
        XCTAssertTrue(mark.project(in: try XCTUnwrap(model.preview?.annotationGeometry)).isEmpty)
        model.undo()
        await model.settle()
        XCTAssertEqual(mark.project(in: try XCTUnwrap(model.preview?.annotationGeometry)).count, 1)
        XCTAssertEqual(model.marks.count, 1)
    }

    func testCounterNotesFollowStitchHistoryAndVisibleProjections() async throws {
        let model = makeModel()
        model.insert([loaded(), loaded()].map { ScreenshotStitchModel.Item.make($0) })
        await model.settle()
        let geometry = try XCTUnwrap(model.preview?.annotationGeometry)
        let counters = geometry.images.map { image in
            ScreenshotAnnotation(kind: .counter(center: CGPoint(x: image.visible.midX, y: image.visible.midY)))
        }
        model.replaceMarks(counters.map { ScreenshotStitchMark($0, in: geometry) }, label: "screenshot.tool.counter")
        let markup = model.markup
        markup.setAnnotating(true)
        markup.setCounterNote("  First  ", for: counters[0].id)
        markup.setCounterNote("Second", for: counters[1].id)
        markup.selectCounter(counters[1].id)
        markup.perform(.counterStart(4))
        markup.perform(.counterLabel(.letter))

        func notes() throws -> [ScreenshotCounterNote] {
            let preview = try XCTUnwrap(model.preview)
            let annotations = model.marks.flatMap { $0.project(in: preview.annotationGeometry).map(\.annotation) }
            return ScreenshotCounterNote.entries(in: annotations, crop: preview.annotationGeometry.bounds)
        }

        XCTAssertEqual(try notes().map(\.text), ["First", "Second"])
        XCTAssertEqual(try notes().last?.label, "E")
        model.update { $0.arrangement = .grid }
        await model.settle()
        XCTAssertEqual(try notes().map(\.text), ["First", "Second"])
        markup.perform(.undo)
        await model.settle()

        let secondFrame = geometry.images[1].visible
            .applying(CGAffineTransform(scaleX: model.outputScale, y: model.outputScale))
        model.setCanvasRect(secondFrame.integral)
        await model.settle()
        XCTAssertEqual(try notes().map(\.id), [counters[1].id])
        XCTAssertEqual(try notes().last?.label, "E")
        markup.perform(.undo)
        await model.settle()
        XCTAssertEqual(try notes().map(\.id), counters.map(\.id))

        markup.selectCounter(counters[0].id)
        markup.deleteMark()
        XCTAssertEqual(try notes().last?.label, "D")
        markup.perform(.undo)
        XCTAssertEqual(try notes().last?.label, "E")
        markup.perform(.redo)
        XCTAssertEqual(try notes().map(\.text), ["Second"])

        markup.setCounterNote("  ", for: counters[1].id)
        XCTAssertTrue(try notes().isEmpty)
        markup.perform(.undo)
        XCTAssertEqual(try notes().map(\.text), ["Second"])
    }

    func testWholeCanvasCropCanBeReopenedAndUndone() async throws {
        let model = makeModel()
        model.insert([ScreenshotStitchModel.Item.make(loaded(400, 600))])
        await model.settle()
        let full = try XCTUnwrap(model.preview)
        let markup = model.markup
        markup.perform(.crop)
        await model.settle()
        markup.updatePreview(try XCTUnwrap(model.preview))
        let draft = try XCTUnwrap(markup.cropDraft)
        markup.perform(.cropAspect(.square))
        let square = try XCTUnwrap(markup.cropDraft)
        XCTAssertEqual(square.width, square.height)
        XCTAssertLessThan(square.height, draft.height)
        markup.perform(.applyCrop)
        await model.settle()
        XCTAssertFalse(markup.isCropping)
        XCTAssertEqual(model.preview?.outputSize.width, model.preview?.outputSize.height)
        XCTAssertEqual(model.undoLabel, "screenshot.edit.crop")
        markup.perform(.crop)
        await model.settle()
        let reopened = try XCTUnwrap(model.preview)
        markup.updatePreview(reopened)
        XCTAssertTrue(reopened.showsUncroppedCanvas)
        XCTAssertGreaterThan(reopened.extent.height, reopened.canvasRect.height)
        markup.perform(.crop)
        markup.perform(.undo)
        await model.settle()
        XCTAssertEqual(model.preview?.outputSize, full.outputSize)
    }

    func testTypingAndStyleChangesUseTheSharedEditorAndHistory() async throws {
        let model = makeModel()
        model.insert([ScreenshotStitchModel.Item.make(loaded(400, 600))])
        await model.settle()
        let frame = try XCTUnwrap(model.preview?.annotationGeometry.images.first?.visible)
        let origin = CGPoint(x: frame.minX + 20, y: frame.minY + 20)
        let markup = model.markup
        markup.selectTool(.text)
        XCTAssertEqual(markup.press(at: origin, clickCount: 1, shift: false, reach: 10), .beginText(at: origin))
        markup.typing(true)
        markup.finishText("   ", at: origin, width: 120)
        XCTAssertTrue(model.marks.isEmpty)

        XCTAssertEqual(markup.press(at: origin, clickCount: 1, shift: false, reach: 10), .beginText(at: origin))
        markup.typing(true)
        markup.finishText("Two\nlines", at: origin, width: 120)
        XCTAssertEqual(markup.editor.selected?.editableText?.text, "Two\nlines")
        let original = model.marks
        markup.perform(.styleChange(began: true))
        markup.perform(.size(26))
        markup.perform(.size(32))
        markup.perform(.styleChange(began: false))
        XCTAssertEqual(markup.editor.selected?.size, 32)
        markup.perform(.undo)
        XCTAssertEqual(model.marks, original)
        XCTAssertEqual(model.undoLabel, "screenshot.tool.text")
        markup.perform(.undo)
        XCTAssertTrue(model.marks.isEmpty)
        markup.perform(.redo)
        XCTAssertEqual(model.marks, original)
    }
}
