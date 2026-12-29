import AppKit
import SwiftUI
import XCTest
@testable import Typeflux

/// The arithmetic behind the stitch window: sizes, reordering, and turning drags into pixels.
@MainActor
final class ScreenshotStitchGeometryTests: XCTestCase {
    func testCheckmarksShowOnTheirSwatches() {
        XCTAssertEqual(ScreenshotBackgroundPalette.checkmarkColor(on: .white), .black)
        XCTAssertEqual(ScreenshotBackgroundPalette.checkmarkColor(on: .mint), .black)
        XCTAssertEqual(ScreenshotBackgroundPalette.checkmarkColor(on: .lavender), .white)
        XCTAssertEqual(ScreenshotBackgroundPalette.checkmarkColor(on: .transparent), ScreenshotControls.ink)
    }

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
        XCTAssertEqual(ScreenshotStitchPreview.zoomText(outputSize: CGSize(width: 2000, height: 1000),
                                                        previewWidth: 500),
                       "25%")
        XCTAssertEqual(ScreenshotStitchPreview.zoomText(outputSize: .zero, previewWidth: 500), "100%")
        XCTAssertNil(ScreenshotStitchPreview.notice(cutsImages: false, isReduced: false))
        XCTAssertNotEqual(ScreenshotStitchPreview.notice(cutsImages: true, isReduced: true),
                          ScreenshotStitchPreview.notice(cutsImages: false, isReduced: true))
        XCTAssertEqual(ScreenshotStitchView.size(for: CGSize(width: 3000, height: 3000)), ScreenshotStitchView.size)
        XCTAssertEqual(ScreenshotStitchView.size(for: CGSize(width: 500, height: 500)), CGSize(width: 860, height: 600))
        XCTAssertEqual(ScreenshotStitchView.size(for: CGSize(width: 1100, height: 760)), CGSize(width: 1052, height: 688))
    }

    func testStitchEditorFitsOnlyAfterTheFirstUsableLayout() {
        var zoom = ScreenshotStitchInitialZoom()
        let canvas = CGSize(width: 800, height: 1000)
        XCTAssertNil(zoom.takeFit(viewport: CGSize(width: 400, height: 0), canvas: canvas, fitsWholeCanvas: false))
        XCTAssertEqual(zoom.takeFit(viewport: CGSize(width: 400, height: 250), canvas: canvas, fitsWholeCanvas: false),
                       0.5)
    }

    func testSwitchingStitchToolsDoesNotRequestAnotherZoom() {
        var zoom = ScreenshotStitchInitialZoom()
        let viewport = CGSize(width: 400, height: 250)
        let canvas = CGSize(width: 800, height: 1000)
        let uncropped = CGSize(width: 1000, height: 2000)
        XCTAssertEqual(zoom.takeFit(viewport: viewport, canvas: canvas, fitsWholeCanvas: false), 0.5)

        XCTAssertNil(zoom.takeFit(viewport: viewport, canvas: canvas, fitsWholeCanvas: false))
        XCTAssertNil(zoom.takeFit(viewport: viewport, canvas: uncropped, fitsWholeCanvas: true))
        XCTAssertNil(zoom.takeFit(viewport: viewport, canvas: uncropped, fitsWholeCanvas: true))
        XCTAssertNil(zoom.takeFit(viewport: viewport, canvas: canvas, fitsWholeCanvas: false))
        XCTAssertEqual(ScreenshotStitchInitialZoom.fit(viewport: viewport, canvas: uncropped, fitsWholeCanvas: true),
                       0.125, "An explicit fit can still use the whole crop canvas")
    }

    func testRowsOfDifferentHeightsAreReordered() {
        // Rows from 0, 102 and 304, with middles at 50, 202 and 329.
        let heights: [CGFloat] = [100, 200, 50]
        func target(_ index: Int, _ offset: CGFloat) -> Int {
            ScreenshotStitchStrip.target(from: index, offset: offset, heights: heights)
        }
        XCTAssertEqual(target(0, 0), 0)
        XCTAssertEqual(target(0, 150), 0, "Not past the next row's middle yet")
        XCTAssertEqual(target(0, 160), 1)
        XCTAssertEqual(target(0, 900), 2, "Past the end lands last")
        XCTAssertEqual(target(2, -130), 1)
        XCTAssertEqual(target(2, -900), 0, "Above the top lands first")
        XCTAssertEqual(target(7, 10), 7, "An index that is gone changes nothing")
        func shifts(_ from: Int?, _ to: Int?) -> [CGFloat] {
            heights.indices.map { ScreenshotStitchStrip.shift(of: $0, from: from, to: to, heights: heights) }
        }
        XCTAssertEqual(shifts(0, 1), [0, -102, 0], "The rows passed close the gap")
        XCTAssertEqual(shifts(2, 0), [52, 52, 0])
        XCTAssertEqual(shifts(1, 1), [0, 0, 0])
        XCTAssertEqual(shifts(nil, nil), [0, 0, 0])
    }

    func testMeasurementsFollowTheWindowWidth() {
        let wide = ScreenshotStitchMetrics(windowWidth: 1200), narrow = ScreenshotStitchMetrics(windowWidth: 979)
        XCTAssertFalse(ScreenshotStitchMetrics(windowWidth: 980).isNarrow)
        XCTAssertEqual([wide.sidebarWidth, wide.inspectorWidth, wide.thumbnailWidth], [168, 240, 140])
        XCTAssertEqual([narrow.sidebarWidth, narrow.inspectorWidth, narrow.thumbnailWidth], [132, 228, 104])
        XCTAssertEqual(wide.thumbnailHeight(for: CGSize(width: 1600, height: 1000)), 88)
        XCTAssertEqual(wide.thumbnailHeight(for: CGSize(width: 400, height: 5000)), 116, "A long image shows its top")
        XCTAssertEqual(wide.thumbnailHeight(for: CGSize(width: 5000, height: 400)), 50)
        XCTAssertEqual(wide.thumbnailHeight(for: .zero), 50)
        let palette = ScreenshotBackgroundPalette.Grid(width: wide.inspectorContentWidth)
        XCTAssertEqual(palette.spacing * 6 + palette.side * 7, 208, accuracy: 0.001)
        XCTAssertGreaterThan(ScreenshotBackgroundPalette.Grid(width: narrow.inspectorContentWidth).spacing, 3,
                             "Room for the selected swatch's ring")
        XCTAssertEqual(ScreenshotBackgroundPalette.Grid(columns: 1, width: 100).spacing, 0)
        XCTAssertTrue(ScreenshotBackgroundPalette.isLight(.white))
        XCTAssertFalse(ScreenshotBackgroundPalette.isLight(.black))
        XCTAssertEqual(ScreenshotStitchSlider.text(0.3, isShare: true), "30%")
        XCTAssertEqual(ScreenshotStitchSlider.text(15.6, isShare: false), "16")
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
