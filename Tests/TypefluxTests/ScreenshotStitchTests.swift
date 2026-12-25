import CoreGraphics
import ImageIO
@testable import Typeflux
import UniformTypeIdentifiers
import XCTest

/// The pure parts of stitching: layout, overlap detection, rendering, loading files and the settings.
final class ScreenshotStitchTests: XCTestCase {
    private typealias Pixels = ScreenshotMosaicEffects.Pixels

    private func settings(_ mode: ScreenshotStitchSettings.Mode = .gap,
                          _ arrangement: ScreenshotStitchSettings.Arrangement = .vertical,
                          uniform: Bool = true, spacing: CGFloat = 10, padding: CGFloat = 20,
                          columns: Int = 2) -> ScreenshotStitchSettings {
        var settings = ScreenshotStitchSettings()
        settings.mode = mode
        settings.arrangement = arrangement
        settings.uniformSize = uniform
        settings.spacing = spacing
        settings.frame.padding = padding
        settings.columns = columns
        return settings
    }

    // MARK: Settings

    func testNormalizedSettingsClampAndKeepTheFrameOn() {
        var value = ScreenshotStitchSettings()
        value.columns = 9
        value.spacing = 400
        value.frame.isEnabled = false
        let normalized = value.normalized
        XCTAssertEqual(normalized.columns, 6)
        XCTAssertEqual(normalized.spacing, 64)
        XCTAssertTrue(normalized.frame.isEnabled)
        value.columns = 0
        value.spacing = .nan
        XCTAssertEqual(value.normalized.columns, 2)
        XCTAssertEqual(value.normalized.spacing, 16)
    }

    func testSeamlessHasNoSpacingOrPaddingAndOnlyVerticalRemovesOverlap() {
        let gap = settings(.gap)
        XCTAssertEqual(gap.effectiveSpacing, 10)
        XCTAssertEqual(gap.effectivePadding, 20)
        XCTAssertFalse(gap.canRemoveOverlap)
        let seamless = settings(.seamless)
        XCTAssertEqual(seamless.effectiveSpacing, 0)
        XCTAssertEqual(seamless.effectivePadding, 0)
        XCTAssertTrue(seamless.removesOverlapNow)
        var off = seamless
        off.removesOverlap = false
        XCTAssertFalse(off.removesOverlapNow)
        XCTAssertFalse(settings(.seamless, .grid).canRemoveOverlap)
    }

    func testSettingsStoreRoundTripsAndIgnoresUnknownValues() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "stitch-\(UUID().uuidString)"))
        let store = ScreenshotStitchSettingsStore(defaults: defaults)
        XCTAssertEqual(store.load(), ScreenshotStitchSettings().normalized)
        var value = settings(.seamless, .grid, uniform: false, spacing: 30, padding: 70, columns: 4)
        value.removesOverlap = false
        value.frame.background = .white
        value.frame.cornerRadius = 5
        value.frame.shadow = 0.5
        store.save(value)
        XCTAssertEqual(store.load(), value.normalized)
        defaults.set(["mode": "diagonal", "arrangement": "spiral", "background": "nope"], forKey: "screenshot.stitch.settings")
        XCTAssertEqual(store.load().mode, .gap)
        XCTAssertEqual(store.load().arrangement, .vertical)
    }

    func testCustomBackgroundColorsNormalizeAndPersistPerMode() throws {
        XCTAssertNil(ScreenshotStitchSettings.CustomColor(components: [1, 2, 3]))
        let raw = try XCTUnwrap(ScreenshotStitchSettings.CustomColor(components: [2, -1, 0.5, Double.nan]))
        let clamped = raw.normalized
        XCTAssertEqual(clamped, ScreenshotStitchSettings.CustomColor(red: 1, green: 0, blue: 0.5, alpha: 0))

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "stitch-\(UUID().uuidString)"))
        let store = ScreenshotStitchSettingsStore(defaults: defaults)
        var value = ScreenshotStitchSettings()
        value.frame.background = .mint
        value.setCustomBackground(.init(red: 0.8, green: 0.2, blue: 0.4))
        XCTAssertEqual(value.backgroundPreset, .mint)
        XCTAssertEqual(value.backgroundCustomColor, ScreenshotStitchSettings.CustomColor(red: 0.8, green: 0.2, blue: 0.4))
        XCTAssertFalse(value.backgroundIsTransparent)
        value.setBackgroundPreset(.ocean)
        XCTAssertNil(value.backgroundCustomColor)
        XCTAssertEqual(value.frame.background, .ocean)

        value.mode = .seamless
        value.setBackgroundPreset(.transparent)
        XCTAssertTrue(value.backgroundIsTransparent)
        value.setCustomBackground(.init(red: 0.1, green: 0.3, blue: 0.7))
        XCTAssertFalse(value.backgroundIsTransparent)
        // Choosing a preset clears only that mode's custom color.
        value.mode = .gap
        value.setCustomBackground(.init(red: 0.2, green: 0.4, blue: 0.6))
        value.mode = .seamless
        XCTAssertEqual(value.backgroundCustomColor, ScreenshotStitchSettings.CustomColor(red: 0.1, green: 0.3, blue: 0.7))

        store.save(value)
        XCTAssertEqual(store.load(), value.normalized)
        // Older saved settings keep their gap background and default the seamless one to white.
        defaults.set(["mode": "seamless", "background": "charcoal"], forKey: "screenshot.stitch.settings")
        let legacy = store.load()
        XCTAssertEqual(legacy.frame.background, .charcoal)
        XCTAssertEqual(legacy.seamlessBackground, .white)
        XCTAssertNil(legacy.seamlessCustomColor)
    }

    // MARK: Layout

    func testVerticalUniformScalesDownToTheNarrowestAndAddsSpacingAndPadding() {
        let layout = ScreenshotStitchLayout.make(sizes: [CGSize(width: 200, height: 100), CGSize(width: 100, height: 80)],
                                                 settings: settings(), scale: 2)
        // Spacing 10 pt and padding 20 pt at 2×.
        XCTAssertEqual(layout.frames, [CGRect(x: 40, y: 40, width: 100, height: 50),
                                       CGRect(x: 40, y: 110, width: 100, height: 80)])
        XCTAssertEqual(layout.canvas, CGSize(width: 180, height: 230))
        XCTAssertFalse(layout.isReduced)
        XCTAssertEqual(layout.index(at: CGPoint(x: 50, y: 120)), 1)
        XCTAssertNil(layout.index(at: .zero))
    }

    func testVerticalWithoutUniformCentersNarrowerImages() {
        let layout = ScreenshotStitchLayout.make(sizes: [CGSize(width: 200, height: 100), CGSize(width: 100, height: 80)],
                                                 settings: settings(.seamless, uniform: false), scale: 1)
        XCTAssertEqual(layout.frames, [CGRect(x: 0, y: 0, width: 200, height: 100),
                                       CGRect(x: 50, y: 100, width: 100, height: 80)])
        XCTAssertEqual(layout.canvas, CGSize(width: 200, height: 180))
    }

    func testHorizontalUniformMatchesTheShortestHeight() {
        let layout = ScreenshotStitchLayout.make(sizes: [CGSize(width: 100, height: 200), CGSize(width: 50, height: 100)],
                                                 settings: settings(.seamless, .horizontal), scale: 1)
        XCTAssertEqual(layout.frames, [CGRect(x: 0, y: 0, width: 50, height: 100),
                                       CGRect(x: 50, y: 0, width: 50, height: 100)])
        let mixed = ScreenshotStitchLayout.make(sizes: [CGSize(width: 100, height: 200), CGSize(width: 50, height: 100)],
                                                settings: settings(.gap, .horizontal, uniform: false, spacing: 4,
                                                                   padding: 0), scale: 1)
        XCTAssertEqual(mixed.frames[1], CGRect(x: 104, y: 50, width: 50, height: 100))
        XCTAssertEqual(mixed.canvas, CGSize(width: 154, height: 200))
    }

    func testGridFillsTheShortestColumnAndNeverEnlarges() {
        let sizes = [CGSize(width: 100, height: 100), CGSize(width: 200, height: 100), CGSize(width: 100, height: 50)]
        let uniform = ScreenshotStitchLayout.make(sizes: sizes, settings: settings(.seamless, .grid), scale: 1)
        // The third image goes under the second, whose column is the shorter one.
        XCTAssertEqual(uniform.frames, [CGRect(x: 0, y: 0, width: 100, height: 100),
                                        CGRect(x: 100, y: 0, width: 100, height: 50),
                                        CGRect(x: 100, y: 50, width: 100, height: 50)])
        XCTAssertEqual(uniform.canvas, CGSize(width: 200, height: 100))
        let natural = ScreenshotStitchLayout.make(sizes: sizes, settings: settings(.seamless, .grid, uniform: false),
                                                  scale: 1)
        // Cells as wide as the widest image; the narrow ones are centered, not enlarged.
        XCTAssertEqual(natural.frames[0], CGRect(x: 50, y: 0, width: 100, height: 100))
        XCTAssertEqual(natural.canvas.width, 400)
        // More columns than images: one row.
        let wide = ScreenshotStitchLayout.make(sizes: Array(sizes.prefix(2)),
                                               settings: settings(.seamless, .grid, columns: 6), scale: 1)
        XCTAssertEqual(wide.canvas, CGSize(width: 200, height: 100))
    }

    func testGridKeepsReadingOrderForEvenImagesAndCountsTheGap() {
        // Heights a pixel apart from rounding still fill from the left.
        let even = [100, 101, 100, 100].map { CGSize(width: 100, height: CGFloat($0)) }
        let rows = ScreenshotStitchLayout.make(sizes: even, settings: settings(.gap, .grid, spacing: 10, padding: 5),
                                               scale: 1)
        XCTAssertEqual(rows.frames.map(\.minX), [5, 115, 5, 115])
        XCTAssertEqual(rows.frames.map(\.minY), [5, 5, 115, 116])
        XCTAssertEqual(rows.canvas, CGSize(width: 220, height: 221))
        // One tall image: the short ones stack beside it.
        let mixed = [100, 400, 100, 100, 100].map { CGSize(width: 100, height: CGFloat($0)) }
        let packed = ScreenshotStitchLayout.make(sizes: mixed, settings: settings(.seamless, .grid), scale: 1)
        XCTAssertEqual(packed.frames.map(\.minX), [0, 100, 0, 0, 0])
        XCTAssertEqual(packed.canvas, CGSize(width: 200, height: 400))
    }

    func testOversizedResultsAreReducedToTheMaximum() {
        let layout = ScreenshotStitchLayout.make(sizes: Array(repeating: CGSize(width: 100, height: 1000), count: 4),
                                                 settings: settings(.seamless), scale: 1, maxDimension: 2000)
        XCTAssertTrue(layout.isReduced)
        XCTAssertEqual(layout.reduction, 0.5, accuracy: 0.0001)
        XCTAssertEqual(layout.canvas, CGSize(width: 50, height: 2000))
        XCTAssertEqual(layout.unreducedCanvas, CGSize(width: 100, height: 4000))
        XCTAssertEqual(layout.frames[3], CGRect(x: 0, y: 1500, width: 50, height: 500))
    }

    func testManualFramesOverridePositionsAndGrowTheCanvas() {
        let sizes = [CGSize(width: 100, height: 100), CGSize(width: 50, height: 50)]
        let base = settings(.seamless, uniform: false, padding: 0)
        let moved = ScreenshotStitchLayout.make(
            sizes: sizes, settings: base, scale: 1,
            manualFrames: [CGRect(x: 140, y: 20, width: 80, height: 40), nil])
        XCTAssertEqual(moved.frames[0], CGRect(x: 140, y: 20, width: 80, height: 40))
        XCTAssertEqual(moved.frames[1], CGRect(x: 25, y: 100, width: 50, height: 50), "Others keep the auto layout")
        XCTAssertEqual(moved.canvas, CGSize(width: 220, height: 150))
        XCTAssertEqual(moved.unreducedCanvas, moved.canvas)

        let clamped = ScreenshotStitchLayout.make(
            sizes: [sizes[0]], settings: base, scale: 1,
            manualFrames: [CGRect(x: -20, y: -10, width: 0, height: -5)])
        XCTAssertEqual(clamped.frames, [CGRect(x: 0, y: 0, width: 1, height: 1)])
        // Non-finite manual frames are ignored, leaving the automatic layout alone.
        let ignored = ScreenshotStitchLayout.make(
            sizes: [sizes[0]], settings: base, scale: 1,
            manualFrames: [CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)])
        XCTAssertEqual(ignored.frames, [CGRect(x: 0, y: 0, width: 100, height: 100)])
        XCTAssertEqual(ignored.canvas, CGSize(width: 100, height: 100))
    }

    func testManualFramesAreReducedWithTheCanvas() {
        let layout = ScreenshotStitchLayout.make(
            sizes: [CGSize(width: 100, height: 100)],
            settings: settings(.seamless, uniform: false, padding: 0), scale: 1, maxDimension: 200,
            manualFrames: [CGRect(x: 300, y: 100, width: 100, height: 100)])
        XCTAssertEqual(layout.unreducedCanvas, CGSize(width: 400, height: 200))
        XCTAssertEqual(layout.canvas, CGSize(width: 200, height: 100))
        XCTAssertEqual(layout.frames, [CGRect(x: 150, y: 50, width: 50, height: 50)])
        XCTAssertEqual(layout.reduction, 0.5, accuracy: 0.0001)
    }

    func testEmptyAndDegenerateInputs() {
        let empty = ScreenshotStitchLayout.make(sizes: [], settings: settings(), scale: 1)
        XCTAssertEqual(empty.canvas, .zero)
        XCTAssertTrue(empty.frames.isEmpty)
        let zero = ScreenshotStitchLayout.make(sizes: [.zero], settings: settings(.seamless), scale: .nan)
        XCTAssertEqual(zero.canvas, CGSize(width: 1, height: 1))
    }

    // MARK: Overlap

    /// Two captures of one chat: same header and bottom bar, the second scrolled by `shift` rows.
    private func captures(shift: Int, height: Int = 400, header: Int = 30, footer: Int = 20)
        -> (CGImage, CGImage, ScrollCaptureFixtures.Page) {
        let page = ScrollCaptureFixtures.page(width: 96, height: 1600, header: header, footer: footer, seed: 11)
        return (page.frameImage(offset: 0, scrollingHeight: height),
                page.frameImage(offset: shift, scrollingHeight: height), page)
    }

    func testOverlapFindsTheSharedHeaderFooterAndRows() throws {
        let (upper, lower, _) = captures(shift: 300)
        let match = try XCTUnwrap(ScreenshotStitchOverlap.match(
            upper: XCTUnwrap(ScreenshotStitchOverlap.signature(of: upper)),
            lower: XCTUnwrap(ScreenshotStitchOverlap.signature(of: lower))
        ))
        XCTAssertEqual(match.header, 30)
        // Plain rows just above the bottom bar look the same in both images, so they may be counted with the
        // bar instead of the overlap; either way the cut removes exactly the repeated 150 rows.
        XCTAssertEqual(match.upperTrimBottom, 20, accuracy: 4)
        XCTAssertEqual(match.overlap + match.upperTrimBottom, 120)
        XCTAssertEqual(match.lowerTrimTop + match.upperTrimBottom, 150)
    }

    func testStitchingWithTheMatchRebuildsThePage() throws {
        let (upper, lower, page) = captures(shift: 300)
        let match = try XCTUnwrap(ScreenshotStitchOverlap.match(
            upper: XCTUnwrap(ScreenshotStitchOverlap.signature(of: upper)),
            lower: XCTUnwrap(ScreenshotStitchOverlap.signature(of: lower))
        ))
        let pieces = [ScreenshotStitchRenderer.Piece(image: upper, trimBottom: match.upperTrimBottom),
                      ScreenshotStitchRenderer.Piece(image: lower, trimTop: match.lowerTrimTop)]
        let joined = try ScreenshotStitchRenderer.render(pieces, settings: settings(.seamless), scale: 1)
        XCTAssertEqual(joined.height, 30 + 700 + 20)
        let pixels = try XCTUnwrap(Pixels(joined, space: ScrollCaptureFixtures.space))
        XCTAssertEqual(pixels.bytes, page.expected(lastOffset: 300, scrollingHeight: 400))
    }

    func testUnrelatedOrDifferentImagesDoNotMatch() throws {
        let (upper, _, _) = captures(shift: 0)
        let other = ScrollCaptureFixtures.page(width: 96, height: 600, seed: 99).frameImage(offset: 0, scrollingHeight: 400)
        let narrow = ScrollCaptureFixtures.page(width: 64, height: 600).frameImage(offset: 0, scrollingHeight: 400)
        let signature = try XCTUnwrap(ScreenshotStitchOverlap.signature(of: upper))
        XCTAssertNil(try ScreenshotStitchOverlap.match(upper: signature,
                                                   lower: XCTUnwrap(ScreenshotStitchOverlap.signature(of: other))))
        XCTAssertNil(try ScreenshotStitchOverlap.match(upper: signature,
                                                   lower: XCTUnwrap(ScreenshotStitchOverlap.signature(of: narrow))))
        // The same image twice: everything is header and footer, nothing to tell apart.
        XCTAssertNil(ScreenshotStitchOverlap.match(upper: signature, lower: signature))
        // Plain images have no detail to align on.
        let plain = ScreenCaptureTestSupport.image(width: 96, height: 400, gray: 0.9)
        let plainSignature = try XCTUnwrap(ScreenshotStitchOverlap.signature(of: plain))
        XCTAssertNil(ScreenshotStitchOverlap.match(upper: plainSignature, lower: plainSignature))
    }

    func testNoOverlapBetweenConsecutivePagesWithoutSharedRows() throws {
        let (upper, lower, _) = captures(shift: 400, header: 0, footer: 0)
        XCTAssertNil(try ScreenshotStitchOverlap.match(upper: XCTUnwrap(ScreenshotStitchOverlap.signature(of: upper)),
                                                   lower: XCTUnwrap(ScreenshotStitchOverlap.signature(of: lower))))
    }

    func testOverlapDetectionIsFastForPhoneScreenshots() throws {
        let page = ScrollCaptureFixtures.page(width: 1170, height: 4000, header: 120, footer: 100, seed: 5)
        let upper = page.frameImage(offset: 0, scrollingHeight: 2300)
        let lower = page.frameImage(offset: 1500, scrollingHeight: 2300)
        let clock = ContinuousClock()
        let start = clock.now
        let match = ScreenshotStitchOverlap.match(upper: try XCTUnwrap(ScreenshotStitchOverlap.signature(of: upper)),
                                                  lower: try XCTUnwrap(ScreenshotStitchOverlap.signature(of: lower)))
        let elapsed = clock.now - start
        XCTAssertEqual(match.map { $0.overlap + $0.upperTrimBottom }, 900)
        print("METRIC overlap_pair_1170x2520_ms=\(elapsed.components.attoseconds / 1_000_000_000_000_000 + elapsed.components.seconds * 1000)")
        XCTAssertLessThan(elapsed, .milliseconds(500))
    }

    // MARK: Rendering

    func testPieceTrimsStayInsideTheImage() {
        let image = ScreenCaptureTestSupport.image(width: 10, height: 20)
        XCTAssertEqual(ScreenshotStitchRenderer.Piece(image: image, trimTop: 5, trimBottom: 5).visibleRows, 5 ..< 15)
        XCTAssertEqual(ScreenshotStitchRenderer.Piece(image: image, trimTop: 50, trimBottom: 50).visibleRows, 19 ..< 20)
        XCTAssertEqual(ScreenshotStitchRenderer.Piece(image: image, trimTop: -3).visibleRows, 0 ..< 20)
        XCTAssertTrue(ScreenshotStitchRenderer.Piece(image: image).visibleImage === image)
        XCTAssertEqual(ScreenshotStitchRenderer.Piece(image: image, trimTop: 4).visibleImage?.height, 16)
    }

    func testGapModeDrawsTheBackgroundAroundTheImages() throws {
        var value = settings(.gap, spacing: 10, padding: 10)
        value.frame.background = .white
        value.frame.shadow = 0
        value.frame.cornerRadius = 0
        let black = ScreenCaptureTestSupport.image(width: 20, height: 20, gray: 0)
        let pieces = [ScreenshotStitchRenderer.Piece(image: black), ScreenshotStitchRenderer.Piece(image: black)]
        let image = try ScreenshotStitchRenderer.render(pieces, settings: value, scale: 1)
        XCTAssertEqual(image.width, 40)
        XCTAssertEqual(image.height, 70)
        let pixels = try XCTUnwrap(Pixels(image, space: ScrollCaptureFixtures.space))
        func gray(_ x: Int, _ y: Int) -> UInt8 { pixels.bytes[(y * pixels.width + x) * 4] }
        XCTAssertEqual(gray(2, 2), 255) // padding
        XCTAssertEqual(gray(20, 20), 0) // first image
        XCTAssertEqual(gray(20, 35), 255) // spacing
        XCTAssertEqual(gray(20, 50), 0) // second image
    }

    func testSeamlessModeFillsAroundNarrowerImagesWithWhite() throws {
        let wide = ScreenCaptureTestSupport.image(width: 40, height: 10, gray: 0)
        let narrow = ScreenCaptureTestSupport.image(width: 20, height: 10, gray: 0)
        let image = try ScreenshotStitchRenderer.render(
            [.init(image: wide), .init(image: narrow)], settings: settings(.seamless, uniform: false), scale: 1)
        let pixels = try XCTUnwrap(Pixels(image, space: ScrollCaptureFixtures.space))
        XCTAssertEqual(pixels.bytes[(15 * 40 + 2) * 4], 255)
        XCTAssertEqual(pixels.bytes[(15 * 40 + 20) * 4], 0)
    }

    func testBackgroundPresetsAndCustomColorsApplyInBothModes() throws {
        let black = ScreenCaptureTestSupport.image(width: 20, height: 20, gray: 0)
        func rgb(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
            let pixels = try XCTUnwrap(Pixels(image, space: ScrollCaptureFixtures.space))
            let offset = (y * pixels.width + x) * 4
            return [0, 1, 2].map { Int(pixels.bytes[offset + $0]) }
        }
        func assertColor(_ actual: [Int], _ expected: [Int], file: StaticString = #filePath,
                         line: UInt = #line) {
            for (a, e) in zip(actual, expected) {
                XCTAssertLessThanOrEqual(abs(a - e), 1, "\(actual) != \(expected)", file: file, line: line)
            }
        }
        var gap = settings(.gap, spacing: 10, padding: 10)
        gap.frame.shadow = 0
        gap.frame.cornerRadius = 0
        gap.setCustomBackground(.init(red: 0.8, green: 0.2, blue: 0.4))
        let gapped = try ScreenshotStitchRenderer.render([.init(image: black), .init(image: black)],
                                                         settings: gap, scale: 1)
        assertColor(try rgb(gapped, 2, 2), [204, 51, 102])
        assertColor(try rgb(gapped, 20, 20), [0, 0, 0])
        assertColor(try rgb(gapped, 20, 35), [204, 51, 102])

        var seamless = settings(.seamless, uniform: false)
        seamless.setBackgroundPreset(.charcoal)
        let wide = ScreenCaptureTestSupport.image(width: 40, height: 10, gray: 0)
        let narrow = ScreenCaptureTestSupport.image(width: 20, height: 10, gray: 0)
        let preset = try ScreenshotStitchRenderer.render(
            [.init(image: wide), .init(image: narrow)], settings: seamless, scale: 1)
        XCTAssertLessThan(try rgb(preset, 2, 15)[0], 80)
        seamless.setCustomBackground(.init(red: 0.2, green: 0.4, blue: 0.6))
        let custom = try ScreenshotStitchRenderer.render(
            [.init(image: wide), .init(image: narrow)], settings: seamless, scale: 1)
        assertColor(try rgb(custom, 2, 15), [51, 102, 153])
        assertColor(try rgb(custom, 20, 15), [0, 0, 0])
    }

    func testManualFramesAreUsedWhenRendering() throws {
        let black = ScreenCaptureTestSupport.image(width: 20, height: 20, gray: 0)
        let gray = ScreenCaptureTestSupport.image(width: 20, height: 20, gray: 0.5)
        let options = settings(.seamless, uniform: false, padding: 0)
        let image = try ScreenshotStitchRenderer.render(
            [.init(image: black), .init(image: gray)], settings: options, scale: 1,
            manualFrames: [CGRect(x: 30, y: 0, width: 20, height: 20), nil])
        XCTAssertEqual(image.width, 50)
        XCTAssertEqual(image.height, 40)
        let pixels = try XCTUnwrap(Pixels(image, space: ScrollCaptureFixtures.space))
        func value(_ x: Int, _ y: Int) -> UInt8 { pixels.bytes[(y * pixels.width + x) * 4] }
        XCTAssertEqual(value(32, 2), 0, "The moved image draws at its manual frame")
        XCTAssertEqual(value(2, 2), 255, "White background fills where it used to be")
        XCTAssertGreaterThan(value(2, 22), 50)
        XCTAssertLessThan(value(2, 22), 200, "The second image keeps the automatic layout")
    }

    func testRenderRejectsMismatchedInput() {
        let image = ScreenCaptureTestSupport.image(width: 10, height: 10)
        let layout = ScreenshotStitchLayout.make(sizes: [CGSize(width: 10, height: 10)], settings: settings(), scale: 1)
        XCTAssertThrowsError(try ScreenshotStitchRenderer.render([], layout: layout, settings: settings(), scale: 1))
        XCTAssertThrowsError(try ScreenshotStitchRenderer.render([.init(image: image), .init(image: image)],
                                                                 layout: layout, settings: settings(), scale: 1))
    }

    func testOutputScaleIsTheMostCommonOne() {
        XCTAssertEqual(ScreenshotStitchRenderer.outputScale([2, 2, 1]), 2)
        XCTAssertEqual(ScreenshotStitchRenderer.outputScale([1, 3]), 3)
        XCTAssertEqual(ScreenshotStitchRenderer.outputScale([]), 1)
        XCTAssertEqual(ScreenshotStitchRenderer.outputScale([0.2]), 1)
    }

    func testThumbnailKeepsTheAspectAndSmallImages() {
        let image = ScreenCaptureTestSupport.image(width: 400, height: 200)
        let small = ScreenshotStitchRenderer.thumbnail(of: image, maxDimension: 100)
        XCTAssertEqual(small.image.width, 100)
        XCTAssertEqual(small.image.height, 50)
        XCTAssertEqual(small.factor, 0.25, accuracy: 0.001)
        XCTAssertTrue(ScreenshotStitchRenderer.thumbnail(of: image, maxDimension: 1000).image === image)
    }

    func testTenPhoneScreenshotsExportQuickly() throws {
        let image = ScreenCaptureTestSupport.image(width: 1170, height: 2532, gray: 0.4)
        let pieces = Array(repeating: ScreenshotStitchRenderer.Piece(image: image), count: 10)
        for (mode, arrangement) in [(ScreenshotStitchSettings.Mode.gap, ScreenshotStitchSettings.Arrangement.grid),
                                    (.seamless, .vertical)] {
            let clock = ContinuousClock()
            let start = clock.now
            let result = try ScreenshotStitchRenderer.render(pieces, settings: settings(mode, arrangement, columns: 5),
                                                             scale: 3)
            let elapsed = clock.now - start
            XCTAssertGreaterThan(result.width, 0)
            print("METRIC export_10x1170x2532_\(mode.rawValue)_\(arrangement.rawValue)_ms=\(Self.milliseconds(elapsed)) size=\(result.width)x\(result.height)")
            XCTAssertLessThan(elapsed, .seconds(3))
        }
    }

    static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    // MARK: Loading

    private func write(_ image: CGImage, as type: UTType, dpi: Double? = nil, orientation: Int? = nil) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("stitch-\(UUID().uuidString).\(type.preferredFilenameExtension ?? "img")")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [:]
        if let dpi { properties[kCGImagePropertyDPIWidth] = dpi; properties[kCGImagePropertyDPIHeight] = dpi }
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testLoaderReadsFormatsScaleAndOrientation() throws {
        let image = ScreenCaptureTestSupport.image(width: 30, height: 20)
        let png = try ScreenshotImageLoader.load(write(image, as: .png, dpi: 144))
        XCTAssertEqual(png.scale, 2)
        XCTAssertEqual(png.type, .png)
        XCTAssertEqual(png.image.width, 30)
        XCTAssertNotNil(png.url)
        XCTAssertEqual(png.name, png.url?.lastPathComponent)
        let jpeg = try ScreenshotImageLoader.load(write(image, as: .jpeg))
        XCTAssertEqual(jpeg.scale, 1)
        XCTAssertEqual(jpeg.type, .jpeg)
        // Rotated a quarter turn: loaded upright.
        let rotated = try ScreenshotImageLoader.load(write(image, as: .jpeg, orientation: 6))
        XCTAssertEqual(rotated.image.width, 20)
        XCTAssertEqual(rotated.image.height, 30)
        let data = try Data(contentsOf: write(image, as: .png))
        XCTAssertEqual(try ScreenshotImageLoader.load(data).image.height, 20)
    }

    func testLoaderRejectsWhatIsNotAnImage() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stitch-\(UUID().uuidString).png")
        try Data("not an image".utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try ScreenshotImageLoader.load(url)) {
            XCTAssertEqual($0 as? ScreenshotImageLoadError, .unreadable)
        }
        XCTAssertThrowsError(try ScreenshotImageLoader.load(URL(fileURLWithPath: "/nonexistent/a.png")))
        XCTAssertThrowsError(try ScreenshotImageLoader.load(Data()))
        XCTAssertTrue(ScreenshotImageLoader.isImage(URL(fileURLWithPath: "/a/b.HEIC")))
        XCTAssertFalse(ScreenshotImageLoader.isImage(URL(fileURLWithPath: "/a/b.txt")))
        XCTAssertFalse(ScreenshotImageLoader.isImage(URL(fileURLWithPath: "/a/b")))
    }

    func testScaleFromPropertiesRoundsAndClamps() {
        XCTAssertEqual(ScreenshotImageLoader.scale(from: [:]), 1)
        XCTAssertEqual(ScreenshotImageLoader.scale(from: [kCGImagePropertyDPIWidth: 216]), 3)
        XCTAssertEqual(ScreenshotImageLoader.scale(from: [kCGImagePropertyDPIHeight: 110]), 1.5)
        XCTAssertEqual(ScreenshotImageLoader.scale(from: [kCGImagePropertyDPIWidth: 72 * 9]), 4)
        XCTAssertEqual(ScreenshotImageLoader.scale(from: [kCGImagePropertyDPIWidth: 10]), 1)
    }

    func testEncodeKeepsWritableFormatsOnly() throws {
        let image = ScreenCaptureTestSupport.image(width: 8, height: 8)
        for type in [UTType.png, .jpeg, .tiff] {
            let data = try XCTUnwrap(ScreenshotImageLoader.encode(image, scale: 2, as: type))
            let loaded = try ScreenshotImageLoader.load(data)
            XCTAssertEqual(loaded.type, type)
            XCTAssertEqual(loaded.scale, 2)
        }
        XCTAssertNil(ScreenshotImageLoader.encode(image, scale: 1, as: .gif))
        XCTAssertNil(ScreenshotImageLoader.encode(image, scale: 1, as: .webP))
    }

    func testThumbnailsAndRecentImages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stitch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let image = ScreenCaptureTestSupport.image(width: 300, height: 100)
        var urls: [URL] = []
        for index in 0 ..< 3 {
            let url = directory.appendingPathComponent("\(index).png")
            try XCTUnwrap(ScreenshotImageLoader.encode(image, scale: 1, as: .png)).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index) * 100)],
                                                  ofItemAtPath: url.path)
            urls.append(url)
        }
        try Data("x".utf8).write(to: directory.appendingPathComponent("notes.txt"))
        XCTAssertEqual(ScreenshotImageLoader.recentImages(in: directory, limit: 2).map(\.lastPathComponent),
                       ["2.png", "1.png"])
        XCTAssertTrue(ScreenshotImageLoader.recentImages(in: directory.appendingPathComponent("missing"), limit: 3)
            .isEmpty)
        let thumbnail = try XCTUnwrap(ScreenshotImageLoader.thumbnail(urls[0], maxPixelSize: 60))
        XCTAssertEqual(thumbnail.width, 60)
        XCTAssertNil(ScreenshotImageLoader.thumbnail(directory.appendingPathComponent("none.png"), maxPixelSize: 60))
        XCTAssertNil(ScreenshotImageLoader.thumbnail(directory.appendingPathComponent("none.png"), filling: 60))
        let filled = try XCTUnwrap(ScreenshotImageLoader.thumbnail(urls[0], filling: 8))
        XCTAssertGreaterThanOrEqual(min(filled.width, filled.height), 8)
    }

    func testThumbnailsAreLargeEnoughToFillTheirSquare() {
        // A phone screenshot: its narrow side must still cover the square.
        XCTAssertEqual(ScreenshotImageLoader.longestSide(filling: 128, width: 1170, height: 2532), 277)
        XCTAssertEqual(ScreenshotImageLoader.longestSide(filling: 128, width: 2532, height: 1170), 277)
        XCTAssertEqual(ScreenshotImageLoader.longestSide(filling: 128, width: 500, height: 500), 128)
        // A very long capture stops at six times the side.
        XCTAssertEqual(ScreenshotImageLoader.longestSide(filling: 128, width: 1170, height: 40000), 768)
        XCTAssertEqual(ScreenshotImageLoader.longestSide(filling: 128, width: 0, height: 10, limit: 300), 300)
    }

    // MARK: Crop geometry

    private let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    func testCropAspectRatios() {
        XCTAssertNil(ScreenshotCropAspect.free.ratio(for: bounds.size))
        XCTAssertEqual(ScreenshotCropAspect.original.ratio(for: bounds.size), 4 / 3)
        XCTAssertNil(ScreenshotCropAspect.original.ratio(for: CGSize(width: 1, height: 0)))
        XCTAssertEqual(ScreenshotCropAspect.square.ratio(for: bounds.size), 1)
        XCTAssertEqual(ScreenshotCropAspect.sixteenNine.ratio(for: bounds.size), 16 / 9)
    }

    func testCropHitFindsHandlesEdgesAndInside() {
        let rect = CGRect(x: 100, y: 100, width: 100, height: 80)
        XCTAssertEqual(ScreenshotCropGeometry.handlePoints(of: rect).count, 8)
        XCTAssertEqual(ScreenshotCropGeometry.hit(CGPoint(x: 102, y: 98), in: rect, reach: 8), .topLeft)
        XCTAssertEqual(ScreenshotCropGeometry.hit(CGPoint(x: 200, y: 180), in: rect, reach: 8), .bottomRight)
        XCTAssertEqual(ScreenshotCropGeometry.hit(CGPoint(x: 120, y: 103), in: rect, reach: 8), .top)
        XCTAssertEqual(ScreenshotCropGeometry.hit(CGPoint(x: 198, y: 120), in: rect, reach: 8), .right)
        XCTAssertEqual(ScreenshotCropGeometry.hit(CGPoint(x: 101, y: 160), in: rect, reach: 8), .left)
        XCTAssertEqual(ScreenshotCropGeometry.hit(CGPoint(x: 120, y: 179), in: rect, reach: 8), .bottom)
        XCTAssertEqual(ScreenshotCropGeometry.hit(CGPoint(x: 150, y: 140), in: rect, reach: 8), .inside)
        XCTAssertNil(ScreenshotCropGeometry.hit(CGPoint(x: 20, y: 20), in: rect, reach: 8))
    }

    func testCropDragResizesMovesAndStaysInBounds() {
        let start = CGRect(x: 100, y: 100, width: 100, height: 80)
        XCTAssertEqual(ScreenshotCropGeometry.drag(.right, from: start, by: CGSize(width: 50, height: 9), in: bounds,
                                                   ratio: nil), CGRect(x: 100, y: 100, width: 150, height: 80))
        XCTAssertEqual(ScreenshotCropGeometry.drag(.topLeft, from: start, by: CGSize(width: -200, height: -200),
                                                   in: bounds, ratio: nil), CGRect(x: 0, y: 0, width: 200, height: 180))
        // Never thinner than the minimum.
        XCTAssertEqual(ScreenshotCropGeometry.drag(.left, from: start, by: CGSize(width: 500, height: 0), in: bounds,
                                                   ratio: nil).width, ScreenshotCropGeometry.minimumSide)
        XCTAssertEqual(ScreenshotCropGeometry.drag(.inside, from: start, by: CGSize(width: 1000, height: -1000),
                                                   in: bounds, ratio: nil), CGRect(x: 300, y: 0, width: 100, height: 80))
    }

    func testCropDragKeepsTheAspect() {
        let start = CGRect(x: 100, y: 100, width: 100, height: 100)
        let wider = ScreenshotCropGeometry.drag(.right, from: start, by: CGSize(width: 20, height: 0), in: bounds,
                                                ratio: 1)
        XCTAssertEqual(wider.width, wider.height, accuracy: 0.001)
        XCTAssertEqual(wider.width, 120, accuracy: 0.001)
        let corner = ScreenshotCropGeometry.drag(.bottomRight, from: start, by: CGSize(width: 60, height: 10),
                                                 in: bounds, ratio: 1)
        XCTAssertEqual(corner.width, corner.height, accuracy: 0.001)
        let taller = ScreenshotCropGeometry.drag(.top, from: start, by: CGSize(width: 0, height: -40), in: bounds,
                                                 ratio: 2)
        XCTAssertEqual(taller.width / taller.height, 2, accuracy: 0.01)
        // Too big for the image: shrunk to fit, still in proportion.
        let huge = ScreenshotCropGeometry.drag(.bottomRight, from: start, by: CGSize(width: 900, height: 900),
                                               in: bounds, ratio: 1)
        XCTAssertTrue(bounds.contains(huge))
        XCTAssertEqual(huge.width, huge.height, accuracy: 1)
    }

    func testCenteredBoxAndDraggedBox() {
        XCTAssertEqual(ScreenshotCropGeometry.centered(ratio: nil, in: bounds, around: bounds), bounds)
        XCTAssertEqual(ScreenshotCropGeometry.centered(ratio: 1, in: bounds, around: bounds),
                       CGRect(x: 50, y: 0, width: 300, height: 300))
        XCTAssertEqual(ScreenshotCropGeometry.centered(ratio: 4, in: bounds, around: bounds),
                       CGRect(x: 0, y: 100, width: 400, height: 100))
        XCTAssertEqual(ScreenshotCropGeometry.box(from: CGPoint(x: 50, y: 50), to: CGPoint(x: 10, y: 20), in: bounds,
                                                  ratio: nil), CGRect(x: 10, y: 20, width: 40, height: 30))
        let square = ScreenshotCropGeometry.box(from: .zero, to: CGPoint(x: 100, y: 20), in: bounds, ratio: 1)
        XCTAssertEqual(square, CGRect(x: 0, y: 0, width: 100, height: 100))
    }

    func testSnappedBoxLandsOnWholePixels() {
        let snapped = ScreenshotCropGeometry.snapped(CGRect(x: 10.2, y: 10.3, width: 50.1, height: 20.4), scale: 2,
                                                     in: bounds)
        XCTAssertEqual(snapped, CGRect(x: 10, y: 10.5, width: 50.5, height: 20))
        XCTAssertEqual(ScreenshotCropGeometry.snapped(CGRect(x: 1, y: 1, width: 0.1, height: 0.1), scale: 1,
                                                      in: bounds).size, CGSize(width: 1, height: 1))
    }

    @MainActor
    func testCropOverlaySizeText() {
        XCTAssertEqual(ScreenshotCropOverlayView.sizeText(CGRect(x: 0, y: 0, width: 100.4, height: 50), scale: 2),
                       "201 × 100")
    }
}
