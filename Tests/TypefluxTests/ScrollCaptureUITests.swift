import AppKit
import CoreVideo
@testable import Typeflux
import XCTest

/// The scrolling capture's panels, bar and preview, and its driver, monitor and stream settings.
@MainActor
// swiftlint:disable:next type_body_length
final class ScrollCaptureUITests: XCTestCase {
    private typealias Key = ScreenshotOverlayView.Key
    private let display = CGRect(x: 0, y: 0, width: 800, height: 600)

    private final class Calls {
        var pauses = 0, undos = 0, cancels = 0, finishes = 0, allows = 0
    }

    private func actions(_ calls: Calls) -> ScrollCaptureActions {
        ScrollCaptureActions(togglePause: { calls.pauses += 1 }, undo: { calls.undos += 1 },
                             cancel: { calls.cancels += 1 }, finish: { calls.finishes += 1 },
                             openAccessibilitySettings: { calls.allows += 1 })
    }

    // MARK: Layout

    func testDimPanelsSurroundTheRegionAndLeaveItOpen() {
        let region = CGRect(x: 100, y: 50, width: 300, height: 200)

        let rects = ScrollCaptureLayout.dimRects(around: region, in: display)

        XCTAssertEqual(rects, [CGRect(x: 0, y: 0, width: 800, height: 50),
                               CGRect(x: 0, y: 250, width: 800, height: 350),
                               CGRect(x: 0, y: 50, width: 100, height: 200),
                               CGRect(x: 400, y: 50, width: 400, height: 200)])
        XCTAssertFalse(rects.contains { $0.intersects(region) })
        let covered = rects.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertEqual(covered, display.width * display.height - region.width * region.height)
        // A region touching the edges needs fewer panels; one off the display dims all of it.
        XCTAssertEqual(ScrollCaptureLayout.dimRects(around: CGRect(x: 0, y: 0, width: 800, height: 300), in: display),
                       [CGRect(x: 0, y: 300, width: 800, height: 300)])
        XCTAssertEqual(ScrollCaptureLayout.dimRects(around: CGRect(x: 900, y: 0, width: 10, height: 10), in: display),
                       [display])
        XCTAssertEqual(ScrollCaptureLayout.outlineRect(around: region), region.insetBy(dx: -2, dy: -2))
    }

    func testTheBarGoesBelowAboveOrInside() {
        let size = CGSize(width: 300, height: 40)

        let below = ScrollCaptureLayout.barFrame(size: size, region: CGRect(x: 100, y: 50, width: 300, height: 200),
                                                 display: display)
        XCTAssertEqual(below, CGRect(x: 100, y: 260, width: 300, height: 40))
        let above = ScrollCaptureLayout.barFrame(size: size, region: CGRect(x: 100, y: 200, width: 300, height: 380),
                                                 display: display)
        XCTAssertEqual(above.maxY, 190)
        let inside = ScrollCaptureLayout.barFrame(size: size, region: display, display: display)
        XCTAssertEqual(inside.maxY, 592)
        let clamped = ScrollCaptureLayout.barFrame(size: size, region: CGRect(x: 700, y: 50, width: 100, height: 100),
                                                   display: display)
        XCTAssertEqual(clamped.maxX, 792, "Kept on the display")
    }

    func testThePreviewGoesRightLeftOrInside() {
        let right = ScrollCaptureLayout.previewFrame(region: CGRect(x: 100, y: 50, width: 300, height: 100),
                                                     display: display)
        XCTAssertEqual(right, CGRect(x: 410, y: 50, width: 132, height: 160), "At least 160 tall")
        let left = ScrollCaptureLayout.previewFrame(region: CGRect(x: 500, y: 50, width: 290, height: 300),
                                                    display: display)
        XCTAssertEqual(left.maxX, 490)
        let inside = ScrollCaptureLayout.previewFrame(region: display, display: display)
        XCTAssertEqual(inside, CGRect(x: 660, y: 8, width: 132, height: 584))
    }

    // MARK: Preview

    private func preview(segmentHeights: [Int], suspicious: Set<Int> = [], header: Int = 0,
                         footer: Int? = nil) -> ScrollCapturePreview {
        ScrollCapturePreview(
            segments: segmentHeights.enumerated().map { index, height in
                ScrollStitcher.Segment(image: ScreenCaptureTestSupport.image(width: 100, height: height),
                                       isSuspicious: suspicious.contains(index))
            },
            footer: footer.map { ScreenCaptureTestSupport.image(width: 100, height: $0) },
            headerHeight: header, width: 100
        )
    }

    func testThePreviewIsScaledToItsWidthAndShowsTheNewestRows() {
        let bounds = CGRect(x: 0, y: 0, width: 66, height: 116)
        // 50 points wide inside the insets: half size.
        let short = ScrollCapturePreviewView.layout(preview(segmentHeights: [100, 40], header: 20, footer: 10),
                                                    in: bounds)
        XCTAssertEqual(short.segments.map(\.frame), [CGRect(x: 8, y: 8, width: 50, height: 50),
                                                     CGRect(x: 8, y: 58, width: 50, height: 20)])
        XCTAssertEqual(short.segments.map(\.isNewest), [false, true])
        XCTAssertEqual(short.header, CGRect(x: 8, y: 8, width: 50, height: 10))
        XCTAssertEqual(short.footer, CGRect(x: 8, y: 78, width: 50, height: 5))

        let tall = ScrollCapturePreviewView.layout(preview(segmentHeights: [100, 100, 100], suspicious: [1]),
                                                   in: bounds)
        XCTAssertEqual(tall.segments.last?.frame.maxY, 108, "Pinned to the newest rows")
        XCTAssertEqual(tall.segments.map(\.isSuspicious), [false, true, false])
        XCTAssertNil(tall.header)
        XCTAssertNil(tall.footer)

        let single = ScrollCapturePreviewView.layout(preview(segmentHeights: [100]), in: bounds)
        XCTAssertEqual(single.segments.map(\.isNewest), [false], "The first frame is not outlined as new")
        XCTAssertTrue(ScrollCapturePreviewView.layout(ScrollCapturePreview(), in: bounds).segments.isEmpty)
    }

    func testThePreviewDraws() throws {
        let view = ScrollCapturePreviewView(frame: CGRect(x: 0, y: 0, width: 132, height: 200))
        view.preview = preview(segmentHeights: [200, 120, 120], suspicious: [1], header: 20, footer: 20)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)

        XCTAssertNil(view.hitTest(CGPoint(x: 10, y: 10)), "Clicks pass through")
        XCTAssertNotNil(bitmap.colorAt(x: 66, y: 100))
    }

    func testHorizontalPreviewKeepsTheNewestColumnsVisible() throws {
        let preview = ScrollCapturePreview(
            axis: .horizontal,
            segments: [200, 100, 100].map {
                ScrollStitcher.Segment(image: ScreenCaptureTestSupport.image(width: $0, height: 100),
                                       isSuspicious: false)
            },
            footer: ScreenCaptureTestSupport.image(width: 20, height: 100), headerHeight: 30, width: 420
        )
        let layout = ScrollCapturePreviewView.layout(preview, in: CGRect(x: 0, y: 0, width: 216, height: 116))
        XCTAssertEqual(layout.segments.map(\.frame), [CGRect(x: -212, y: 8, width: 200, height: 100),
                                                      CGRect(x: -12, y: 8, width: 100, height: 100),
                                                      CGRect(x: 88, y: 8, width: 100, height: 100)])
        XCTAssertEqual(layout.header, CGRect(x: -212, y: 8, width: 30, height: 100))
        XCTAssertEqual(layout.footer, CGRect(x: 188, y: 8, width: 20, height: 100))
        let view = ScrollCapturePreviewView(frame: CGRect(x: 0, y: 0, width: 216, height: 116))
        view.preview = preview
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        XCTAssertNotNil(bitmap.colorAt(x: 100, y: 50))
    }

    // MARK: Bar

    func testTheBarSaysWhatIsHappening() {
        var state = ScrollCaptureViewState()
        XCTAssertEqual(ScrollCaptureBar.message(for: state), L("screenshot.scroll.status.starting"))
        XCTAssertNil(ScrollCaptureBar.sizeText(for: state))
        let statuses: [(ScrollCaptureViewState.Status, String)] = [
            (.manual, "manual"), (.scrolling, "scrolling"), (.paused, "paused"), (.pausedByMouse, "pausedByMouse"),
            (.misaligned, "misaligned"), (.needsAccessibility, "needsAccessibility"), (.finishing, "finishing")
        ]
        for (status, key) in statuses {
            state.status = status
            XCTAssertEqual(ScrollCaptureBar.message(for: state), L("screenshot.scroll.status.\(key)"))
            XCTAssertNotEqual(L("screenshot.scroll.status.\(key)"), "screenshot.scroll.status.\(key)")
        }
        state.pixelSize = ScreenPixelSize(width: 1280, height: 5400)
        XCTAssertEqual(ScrollCaptureBar.sizeText(for: state), "1280 × 5400 px")
        state.status = .manual
        state.lastSegmentSuspicious = true
        XCTAssertEqual(ScrollCaptureBar.message(for: state), L("screenshot.scroll.status.suspicious"))
        state.status = .finishing
        XCTAssertEqual(ScrollCaptureBar.message(for: state), L("screenshot.scroll.status.finishing"),
                       "Making the image outranks a doubtful segment")
        XCTAssertFalse(state.canFinish)
        XCTAssertFalse(state.canToggleAutomatic)
    }

    func testThePreviewOutlinesTheWholeNewestScroll() {
        var value = preview(segmentHeights: [100, 20, 20, 20])
        value.newestStart = 2
        let layout = ScrollCapturePreviewView.layout(value, in: CGRect(x: 0, y: 0, width: 66, height: 200))
        XCTAssertEqual(layout.segments.map(\.isNewest), [false, false, true, true])
        XCTAssertEqual(ScrollCapturePreviewView.newestFrame(layout), CGRect(x: 8, y: 68, width: 50, height: 20))
        XCTAssertNil(ScrollCapturePreviewView.newestFrame(ScrollCapturePreviewView.layout(
            preview(segmentHeights: [100]), in: CGRect(x: 0, y: 0, width: 66, height: 200))))
    }

    func testTheBarsKeysActOnlyWhenTheyCan() {
        let calls = Calls()
        let bar = ScrollCaptureBarView(frame: .zero)
        XCTAssertFalse(bar.handleKey(Key.escape), "No actions yet")
        XCTAssertEqual(bar.show(ScrollCaptureViewState()), .zero)
        bar.actions = actions(calls)

        // Before the first frame only esc does something.
        _ = bar.show(ScrollCaptureViewState())
        for key in [Key.space, Key.delete, Key.returnKey, Key.escape] {
            XCTAssertTrue(bar.handleKey(key))
        }
        XCTAssertEqual([calls.pauses, calls.undos, calls.finishes, calls.cancels], [0, 0, 0, 1])
        XCTAssertFalse(bar.handleKey(Key.keyA))

        var state = ScrollCaptureViewState(status: .scrolling, pixelSize: ScreenPixelSize(width: 10, height: 20),
                                           canUndo: true)
        let size = bar.show(state)
        XCTAssertGreaterThan(size.width, 200)
        XCTAssertEqual(bar.state, state)
        for key in [Key.space, Key.forwardDelete, Key.enter] {
            bar.handleKey(key)
        }
        XCTAssertEqual([calls.pauses, calls.undos, calls.finishes], [1, 1, 1])

        state.status = .needsAccessibility
        _ = bar.show(state)
        bar.handleKey(Key.space)
        XCTAssertEqual(calls.pauses, 2)
        XCTAssertTrue(bar.acceptsFirstResponder)
    }

    func testToolbarMeasuresEachLayoutAndFitsANarrowDisplay() throws {
        let bar = ScrollCaptureBarView(frame: .zero)
        let calls = Calls()
        bar.actions = actions(calls)
        let starting = bar.show(ScrollCaptureViewState())
        let state = ScrollCaptureViewState(status: .needsAccessibility,
                                           pixelSize: ScreenPixelSize(width: 9999, height: 99999), canUndo: true)
        let expanded = bar.show(state)
        let fresh = ScrollCaptureBarView(frame: .zero)
        fresh.actions = actions(calls)
        XCTAssertEqual(expanded, fresh.show(state))
        XCTAssertGreaterThan(expanded.width, starting.width)

        let controller = ScrollCaptureOverlayController(primaryDisplayHeight: { 600 })
        let narrow = CGRect(x: 40, y: 0, width: 340, height: 600)
        controller.present(ScrollCaptureRegion(displayID: 1, displayFrame: narrow, scale: 2, rect: narrow),
                           actions: actions(calls))
        defer { controller.dismiss() }
        controller.update(state, preview: ScrollCapturePreview())

        let panel = try XCTUnwrap(controller.barPanel)
        XCTAssertGreaterThanOrEqual(panel.frame.minX, narrow.minX + ScrollCaptureLayout.margin)
        XCTAssertLessThanOrEqual(panel.frame.maxX, narrow.maxX - ScrollCaptureLayout.margin)
        XCTAssertEqual(panel.frame.height, expanded.height)
        controller.barView?.handleKey(Key.returnKey)
        XCTAssertEqual(calls.finishes, 1)
    }

    func testManualAndAutomaticBarsRenderForReview() throws {
        guard let output = ProcessInfo.processInfo.environment["TYPEFLUX_SCROLL_REVIEW_DIR"] else { return }
        let calls = Calls()
        let bar = ScrollCaptureBarView(frame: .zero)
        bar.actions = actions(calls)
        for status: ScrollCaptureViewState.Status in [.manual, .scrolling, .needsAccessibility] {
            let state = ScrollCaptureViewState(status: status, pixelSize: ScreenPixelSize(width: 1280, height: 3200),
                                               canUndo: true)
            let size = bar.show(state, maximumWidth: status == .needsAccessibility ? 324 : 800)
            bar.frame.size = size
            bar.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
            bar.cacheDisplay(in: bar.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let name = switch status {
            case .manual: "manual-scroll-bar.png"
            case .scrolling: "automatic-scroll-bar.png"
            default: "compact-scroll-bar.png"
            }
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
        }
    }

    // MARK: Panels

    func testTheOverlayLeavesTheRegionUncovered() throws {
        let controller = ScrollCaptureOverlayController(primaryDisplayHeight: { 600 })
        let calls = Calls()
        let region = ScrollCaptureRegion(displayID: 1, displayFrame: display, scale: 2,
                                         rect: CGRect(x: 100, y: 50, width: 300, height: 200))
        controller.update(ScrollCaptureViewState(), preview: ScrollCapturePreview())
        XCTAssertFalse(controller.isPresented)

        controller.present(region, actions: actions(calls))
        defer { controller.dismiss() }

        XCTAssertTrue(controller.isPresented)
        XCTAssertEqual(controller.dimPanels.count, 4)
        // AppKit frames: the region at y = 600 - 250 from the bottom.
        let regionInAppKit = CGRect(x: 100, y: 350, width: 300, height: 200)
        XCTAssertFalse(controller.dimPanels.contains { $0.frame.intersects(regionInAppKit) })
        XCTAssertTrue(controller.dimPanels.allSatisfy(\.ignoresMouseEvents))
        let outline = try XCTUnwrap(controller.outlinePanel)
        XCTAssertTrue(outline.ignoresMouseEvents)
        XCTAssertEqual(outline.frame, regionInAppKit.insetBy(dx: -2, dy: -2))
        XCTAssertNil(outline.contentView?.hitTest(CGPoint(x: 5, y: 5)))
        XCTAssertTrue(try XCTUnwrap(controller.previewPanel).ignoresMouseEvents)
        let barPanel = try XCTUnwrap(controller.barPanel)
        XCTAssertTrue(barPanel.canBecomeKey)
        XCTAssertFalse(barPanel.canBecomeMain)
        XCTAssertFalse(barPanel.ignoresMouseEvents)
        XCTAssertFalse(controller.dimPanels[0].canBecomeKey)
        XCTAssertLessThan(barPanel.frame.maxY, regionInAppKit.minY, "Under the region")
        XCTAssertEqual(controller.automaticScrollRect, region.rect)
        XCTAssertTrue(controller.dimPanels.allSatisfy { $0.level == .screenSaver && $0.isVisible })

        let state = ScrollCaptureViewState(status: .scrolling, pixelSize: ScreenPixelSize(width: 600, height: 900),
                                           canUndo: true)
        controller.update(state, preview: preview(segmentHeights: [400, 300]))
        XCTAssertEqual(controller.barView?.state, state)
        XCTAssertEqual(controller.previewView?.preview.segments.count, 2)
        let viewport = ScrollCaptureFixtures.solid(width: 64, height: 40, gray: 127)
        let toolbarFrame = barPanel.frame
        controller.updateViewport(viewport)
        XCTAssertTrue(controller.previewView?.liveViewport === viewport)
        XCTAssertEqual(controller.previewView?.preview.segments.count, 2)
        XCTAssertEqual(barPanel.frame, toolbarFrame)
        controller.updateViewport(nil)
        XCTAssertNil(controller.previewView?.liveViewport)
        controller.barView?.handleKey(Key.returnKey)
        XCTAssertEqual(calls.finishes, 1)

        let panels = controller.dimPanels + [outline, barPanel]
        controller.dismiss()
        XCTAssertFalse(controller.isPresented)
        XCTAssertNil(controller.automaticScrollRect)
        XCTAssertTrue(panels.allSatisfy { !$0.isVisible })
    }

    func testAutomaticWheelAvoidsTheToolbarInsideTheSelection() throws {
        let controller = ScrollCaptureOverlayController(primaryDisplayHeight: { 600 })
        let secondaryDisplay = display.offsetBy(dx: -800, dy: 80)
        let region = ScrollCaptureRegion(displayID: 2, displayFrame: secondaryDisplay, scale: 2,
                                         rect: secondaryDisplay)
        controller.present(region, actions: actions(Calls()))
        defer { controller.dismiss() }

        let bar = try XCTUnwrap(controller.barPanel)
        let barRect = ScreenCaptureGeometry.flipped(bar.frame, primaryDisplayHeight: 600)
        let pointer = CGPoint(x: barRect.midX, y: barRect.midY)
        XCTAssertTrue(region.rect.contains(pointer))

        let target = try XCTUnwrap(controller.automaticScrollRect)
        XCTAssertTrue(region.rect.contains(target))
        XCTAssertTrue(target.intersection(barRect).isEmpty)

        var posted: [CGEvent] = []
        let driver = ScrollDriver(pointerLocation: { pointer }, warp: { _ in }, post: { posted.append($0) })
        driver.begin(in: target)
        driver.scroll(by: 100)
        let event = try XCTUnwrap(posted.first)
        XCTAssertTrue(target.contains(event.location))
        XCTAssertFalse(barRect.contains(event.location))
    }

    func testTheFillAndOutlineDraw() throws {
        for view in [ScrollCaptureFillView(frame: CGRect(x: 0, y: 0, width: 20, height: 20), color: .black),
                     ScrollCaptureOutlineView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))] {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)).alphaComponent, 1, accuracy: 0.01)
        }
        let outline = ScrollCaptureOutlineView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        let bitmap = try XCTUnwrap(outline.bitmapImageRepForCachingDisplay(in: outline.bounds))
        outline.cacheDisplay(in: outline.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / outline.bounds.width
        let edge = try XCTUnwrap(bitmap.colorAt(x: Int(scale), y: Int(10 * scale)))
        XCTAssertGreaterThan(edge.redComponent, 0.9)
        XCTAssertGreaterThan(edge.greenComponent, 0.9)
        XCTAssertGreaterThan(edge.blueComponent, 0.9)
    }

    // MARK: Driver

    func testTheDriverMovesThePointerInAndBackOut() {
        var pointer = CGPoint(x: 900, y: 900)
        var warps: [CGPoint] = []
        var posted: [CGEvent] = []
        let driver = ScrollDriver(isTrusted: { true }, pointerLocation: { pointer },
                                  warp: { warps.append($0); pointer = $0 }, post: { posted.append($0) })
        let region = CGRect(x: 100, y: 100, width: 200, height: 100)
        XCTAssertTrue(driver.canScroll)

        driver.begin(in: region)
        XCTAssertEqual(warps, [CGPoint(x: 200, y: 150)])
        XCTAssertEqual(driver.anchor, CGPoint(x: 200, y: 150))
        driver.scroll(by: 60)
        let event = try? XCTUnwrap(posted.first)
        XCTAssertEqual(event?.location, CGPoint(x: 200, y: 150))
        XCTAssertEqual(event?.getIntegerValueField(.eventSourceUserData), ScrollDriverEventMark.userData)
        XCTAssertEqual(event?.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -60)

        driver.end()
        XCTAssertEqual(warps.last, CGPoint(x: 900, y: 900), "Back where it was")
        XCTAssertNil(driver.anchor)
        driver.end()
        XCTAssertEqual(warps.count, 2)
    }

    func testTheDriverLeavesAPointerTheUserMoved() {
        var pointer = CGPoint(x: 150, y: 120)
        var warps: [CGPoint] = []
        let driver = ScrollDriver(isTrusted: { false }, pointerLocation: { pointer }, warp: { warps.append($0) },
                                  post: { _ in })
        XCTAssertFalse(driver.canScroll)

        driver.begin(in: CGRect(x: 100, y: 100, width: 200, height: 100))
        XCTAssertTrue(warps.isEmpty, "Already inside")
        XCTAssertEqual(driver.anchor, pointer)
        driver.end()
        XCTAssertTrue(warps.isEmpty)

        pointer = CGPoint(x: 10, y: 10)
        driver.begin(in: CGRect(x: 100, y: 100, width: 200, height: 100))
        pointer = CGPoint(x: 400, y: 400)
        driver.end()
        XCTAssertEqual(warps, [CGPoint(x: 200, y: 150)], "The user moved it: left alone")
    }

    func testTheDriverDoesNotRestoreAnOldPointerAfterResumingAtANewPosition() {
        var pointer = CGPoint(x: 10, y: 10)
        var warps: [CGPoint] = []
        let driver = ScrollDriver(pointerLocation: { pointer },
                                  warp: { warps.append($0); pointer = $0 }, post: { _ in })
        let region = CGRect(x: 100, y: 100, width: 200, height: 100)
        driver.begin(in: region)
        driver.begin(in: region)
        driver.end()
        XCTAssertEqual(warps, [CGPoint(x: 200, y: 150), CGPoint(x: 10, y: 10)])

        warps.removeAll()
        driver.begin(in: region)
        pointer = CGPoint(x: 140, y: 130)
        driver.begin(in: region)
        driver.end()
        XCTAssertEqual(warps, [CGPoint(x: 200, y: 150)])
        XCTAssertEqual(pointer, CGPoint(x: 140, y: 130))
    }

    func testWheelEvents() {
        let up = ScrollDriver.wheelEvent(points: -30.4, at: CGPoint(x: 1, y: 2))
        XCTAssertEqual(up?.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 30)
        XCTAssertNil(ScrollDriver.wheelEvent(points: .infinity, at: .zero))
        let downLimit = ScrollDriver.wheelEvent(points: .greatestFiniteMagnitude, at: .zero)
        let upLimit = ScrollDriver.wheelEvent(points: -.greatestFiniteMagnitude, axis: .horizontal, at: .zero)
        XCTAssertEqual(downLimit?.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), Int64(Int32.min))
        XCTAssertEqual(upLimit?.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), Int64(Int32.max))
        var posted = 0
        let driver = ScrollDriver(isTrusted: { true }, pointerLocation: { .zero }, warp: { _ in },
                                  post: { _ in posted += 1 })
        driver.scroll(by: .nan)
        XCTAssertEqual(posted, 0)
    }

    func testHorizontalWheelEventsUseOnlyTheHorizontalAxis() {
        let event = ScrollDriver.wheelEvent(points: 42, axis: .horizontal, at: CGPoint(x: 12, y: 24))
        XCTAssertEqual(event?.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 0)
        XCTAssertEqual(event?.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), -42)
        XCTAssertEqual(event?.getIntegerValueField(.eventSourceUserData), ScrollDriverEventMark.userData)
    }

    // MARK: Monitor

    func testOnlyTheUsersOwnInputCounts() {
        let point = CGPoint(x: 3, y: 4)
        XCTAssertEqual(ScrollUserActivityMonitor.activity(type: .scrollWheel, userData: 0, location: point), .scrolled)
        XCTAssertNil(ScrollUserActivityMonitor.activity(type: .scrollWheel, userData: ScrollDriverEventMark.userData,
                                                        location: point))
        for type: NSEvent.EventType in [.leftMouseDown, .rightMouseDown, .otherMouseDown] {
            XCTAssertEqual(ScrollUserActivityMonitor.activity(type: type, userData: 0, location: point), .clicked)
        }
        XCTAssertEqual(ScrollUserActivityMonitor.activity(type: .mouseMoved, userData: 0, location: point),
                       .moved(point))
        XCTAssertEqual(ScrollUserActivityMonitor.activity(type: .leftMouseDragged, userData: 0, location: point),
                       .dragged(point))
        XCTAssertNil(ScrollUserActivityMonitor.activity(type: .keyDown, userData: 0, location: point))

        let monitor = ScrollUserActivityMonitor()
        monitor.start { _ in }
        monitor.start { _ in }
        monitor.stop()
        monitor.stop()
    }

    // MARK: Stream

    func testTheStreamCapturesTheRegionAtNativePixels() {
        let region = ScrollCaptureRegion(
            displayID: 3,
            displayFrame: CGRect(x: 1440, y: -200, width: 1920, height: 1080),
            scale: 2,
            rect: CGRect(x: 1540, y: -100, width: 400.5, height: 300)
        )
        XCTAssertEqual(region.localRect, CGRect(x: 100, y: 100, width: 400.5, height: 300))
        XCTAssertEqual(region.pixelSize, ScreenPixelSize(width: 801, height: 600))

        let config = ScreenCaptureStreamFrameSource.configuration(for: region)

        XCTAssertEqual(config.sourceRect, region.localRect)
        XCTAssertEqual(config.width, 801)
        XCTAssertEqual(config.height, 600)
        XCTAssertFalse(config.showsCursor)
        XCTAssertEqual(config.minimumFrameInterval.seconds, 1.0 / 30, accuracy: 0.0001)
        XCTAssertEqual(config.pixelFormat, kCVPixelFormatType_32BGRA)
        let source = ScreenCaptureStreamFrameSource(ownProcessID: 1)
        source.stop()
    }

    func testCancelledStreamDoesNotQueryScreenRecordingAccess() async {
        let source = ScreenCaptureStreamFrameSource()
        let region = ScrollCaptureRegion(displayID: 1, displayFrame: display, scale: 1, rect: display)
        let start = Task { @MainActor in
            do {
                try await source.start(region, onFrame: { _ in }, onError: { _ in })
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        start.cancel()
        let cancelled = await start.value
        XCTAssertTrue(cancelled)
        source.stop()
    }

    func testStreamPixelsAreCopiedOut() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 4, 3, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixels)
        for row in 0 ..< 3 {
            for column in 0 ..< 4 {
                // BGRA: pure blue.
                let offset = row * bytesPerRow + column * 4
                base[offset] = 255
                base[offset + 1] = 0
                base[offset + 2] = 0
                base[offset + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])

        let copied = try XCTUnwrap(ScreenCaptureStreamFrameSource.PixelFrame.copy(of: pixels))
        XCTAssertNil(ScreenCaptureStreamFrameSource.PixelFrame.copy(of: pixels, differentFrom: copied))
        let image = try XCTUnwrap(ScreenCaptureStreamFrameSource.copyImage(of: pixels))
        // Overwriting the buffer afterwards does not change the copy.
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), 0, bytesPerRow * 3)
        CVPixelBufferUnlockBaseAddress(pixels, [])
        XCTAssertNotNil(ScreenCaptureStreamFrameSource.PixelFrame.copy(of: pixels, differentFrom: copied))

        XCTAssertEqual(image.width, 4)
        XCTAssertEqual(image.height, 3)
        let rgba = ScrollCaptureFixtures.bytes(of: image)
        XCTAssertLessThan(rgba[0], 10)
        XCTAssertGreaterThan(rgba[2], 240)
    }
}
