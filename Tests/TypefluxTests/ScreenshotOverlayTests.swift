import AppKit
import SwiftUI
@testable import Typeflux
import XCTest

@MainActor
final class ScreenshotOverlayTests: XCTestCase {
    private typealias Key = ScreenshotOverlayView.Key

    private static func display(id: CGDirectDisplayID = 1, frame: CGRect = CGRect(x: 0, y: 0, width: 200, height: 100),
                                scale: CGFloat = 2) -> ScreenSnapshot.Display {
        ScreenSnapshot.Display(id: id, frame: frame, scale: scale,
                               image: ScreenCaptureTestSupport.image(width: Int(frame.width * scale),
                                                                     height: Int(frame.height * scale), gray: 0))
    }

    func testDimLayersCoverOnlyOutsideTheSelectedRegion() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
        let hole = CGRect(x: 40, y: 20, width: 100, height: 50)
        let frames = ScreenshotOverlayView.dimFrames(in: bounds, around: hole)

        XCTAssertEqual(frames.count, 4)
        XCTAssertEqual(frames.reduce(0) { $0 + $1.width * $1.height },
                       bounds.width * bounds.height - hole.width * hole.height)
        for point in [CGPoint(x: 20, y: 50), CGPoint(x: 180, y: 50), CGPoint(x: 90, y: 10),
                      CGPoint(x: 90, y: 90)] {
            XCTAssertEqual(frames.filter { $0.contains(point) }.count, 1)
        }
        XCTAssertFalse(frames.contains { $0.contains(CGPoint(x: 90, y: 45)) })
        XCTAssertEqual(ScreenshotOverlayView.dimFrames(in: bounds, around: nil).first, bounds)
        XCTAssertEqual(ScreenshotOverlayView.dimFrames(in: bounds, around: bounds).reduce(0) {
            $0 + $1.width * $1.height
        }, 0)
    }

    func testRefreshIntervalUsesDisplayRateOrSixtyHertzFallback() {
        XCTAssertEqual(ScreenshotOverlayView.refreshInterval(maximumFramesPerSecond: 120), 1.0 / 120.0)
        XCTAssertEqual(ScreenshotOverlayView.refreshInterval(maximumFramesPerSecond: 0), 1.0 / 60.0)
    }

    func testLateDisplayPreservesSelectionViewAndKeyboardFocus() throws {
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 100 }, pointerLocation: { CGPoint(x: 20, y: 20) })
        let full = snapshot()
        controller.present(.init(displays: [full.displays[0]], windows: full.windows)) { _ in }
        defer { controller.dismiss() }
        let first = try XCTUnwrap(controller.views.first)
        first.mouseDown(at: CGPoint(x: 10, y: 10), clickCount: 1)
        first.mouseDragged(to: CGPoint(x: 80, y: 60))
        let region = first.selection.rect
        let key = NSApp.keyWindow
        controller.append(.init(displays: [full.displays[1]], windows: full.windows))
        XCTAssertTrue(controller.views[0] === first)
        XCTAssertEqual(first.selection.rect, region)
        XCTAssertTrue(first.selection.isDragging)
        XCTAssertTrue(NSApp.keyWindow === key)
        controller.append(full)
        XCTAssertEqual(controller.views.count, 2)
    }

    func testToolbarGoesBelowAboveOrInside() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let size = CGSize(width: 100, height: 22)

        XCTAssertEqual(ScreenshotOverlayChromeView.toolbarFrame(for: CGRect(x: 100, y: 50, width: 200, height: 100),
                                                             size: size, in: bounds).origin, CGPoint(x: 200, y: 158))
        XCTAssertEqual(ScreenshotOverlayChromeView.toolbarFrame(for: CGRect(x: 100, y: 200, width: 200, height: 95),
                                                             size: size, in: bounds).origin, CGPoint(x: 200, y: 170))
        XCTAssertEqual(ScreenshotOverlayChromeView.toolbarFrame(for: bounds, size: size, in: bounds).origin,
                       CGPoint(x: 292, y: 270))
        XCTAssertGreaterThan(ScreenshotOverlayChromeView.pillSize(for: "100 × 50").width, 16)
    }

    // MARK: Controller

    private func snapshot() -> ScreenSnapshot {
        ScreenSnapshot(displays: [
            Self.display(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 2),
            Self.display(id: 2, frame: CGRect(x: 200, y: 0, width: 300, height: 150), scale: 1)
        ], windows: [])
    }

    func testPrewarmEvictsRemovedDisplaysAndRebuildsChangedGeometry() {
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 100 }, pointerLocation: { .zero })
        let displays = snapshot().displays.map { ScreenCaptureContent.Display(id: $0.id, frame: $0.frame, scale: $0.scale) }
        let original = controller.prewarm(displays: displays)
        var changed = displays[0]
        changed.frame = CGRect(x: changed.frame.minX, y: changed.frame.minY,
                               width: changed.frame.width + 10, height: changed.frame.height)
        changed.scale = 1
        let rebuilt = controller.prewarm(displays: [changed])
        XCTAssertFalse(rebuilt[0] === original[0])
        let restored = controller.prewarm(displays: displays)
        XCTAssertFalse(restored[1] === original[1])
        XCTAssertTrue(restored.allSatisfy { !$0.isVisible && $0.contentView == nil })
        controller.prewarm(displays: [])
    }

    func testControllerReusesOnlyNativePanelsAndRetiresOldCaptureCallbacks() {
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 100 }, pointerLocation: { .zero })
        controller.present(snapshot()) { _ in }
        let originalPanels = controller.panels, originalViews = controller.views
        originalViews[0].selectAll()
        XCTAssertNotNil(originalViews[0].selection.rect)
        controller.dismiss()
        XCTAssertTrue(originalPanels.allSatisfy { !$0.isVisible && $0.contentView == nil })
        XCTAssertTrue(originalViews.allSatisfy { $0.onEvent == nil && $0.onActivate == nil })
        XCTAssertTrue(originalViews.allSatisfy { $0.layer?.sublayers?.first?.contents == nil })
        let diagnostics = ShortcutLatencyEventCollector(), trace = diagnosticTestTrace(.screenshot)
        ShortcutLatency.$eventSink.withValue(diagnostics.sink) {
            ShortcutLatency.$current.withValue(trace) { controller.present(snapshot()) { _ in } }
        }
        defer { controller.dismiss() }
        XCTAssertTrue(controller.panels[0] === originalPanels[0])
        XCTAssertTrue(controller.panels[1] === originalPanels[1])
        XCTAssertFalse(controller.views[0] === originalViews[0])
        XCTAssertNil(controller.views[0].selection.rect)
        XCTAssertEqual(diagnostics.events.filter { $0.stage == .windowCached }.map(\.itemIndex), [1, 2])
        XCTAssertFalse(diagnostics.stages.contains(.windowUncached))
    }

    func testControllerRebuildsChangedDisplaysAndEvictsDisconnectedPanels() {
        var connectedDisplays: Set<CGDirectDisplayID> = [1, 2]
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 100 }, pointerLocation: { .zero },
                                                     connectedDisplayIDs: { connectedDisplays })
        defer { controller.dismiss() }
        controller.present(snapshot()) { _ in }
        let original = controller.panels
        let resized = ScreenSnapshot(displays: [Self.display(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 1)], windows: [])
        controller.present(resized) { _ in }
        XCTAssertEqual(controller.panels.count, 1)
        XCTAssertFalse(controller.panels[0] === original[0])
        XCTAssertFalse(original[0].isVisible)
        XCTAssertFalse(original[1].isVisible)
        controller.present(snapshot()) { _ in }
        XCTAssertTrue(controller.panels[1] === original[1], "A partial capture retains connected displays in the pool")

        connectedDisplays = [1]
        controller.present(resized) { _ in }
        connectedDisplays.insert(2)
        controller.present(snapshot()) { _ in }
        XCTAssertFalse(controller.panels[1] === original[1], "A disconnected display must not stay in the pool")
    }

    func testControllerShowsOnePanelPerDisplayAndConvertsRegions() throws {
        var pointer = CGPoint(x: 250, y: 20)
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 100 }, pointerLocation: { pointer })
        var events: [ScreenshotOverlayEvent] = []
        let diagnostics = ShortcutLatencyEventCollector(), trace = diagnosticTestTrace(.screenshot)
        ShortcutLatency.$eventSink.withValue(diagnostics.sink) {
            ShortcutLatency.$current.withValue(trace) { controller.present(snapshot()) { events.append($0) } }
        }
        defer { controller.dismiss() }
        for stage in [ShortcutLatencyStage.displayViewStarted, .displayViewFinished, .displayPanelStarted,
                      .displayPanelFinished, .displayShowStarted, .displayShowFinished] {
            let events = diagnostics.events.filter { $0.stage == stage }
            XCTAssertEqual(events.map(\.itemIndex), [1, 2])
            XCTAssertTrue(events.allSatisfy { $0.itemCount == 2 && $0.trace == trace })
        }
        XCTAssertEqual(diagnostics.stages.prefix(2), [.overlayStarted, .oldOverlayRetired])
        XCTAssertEqual(diagnostics.stages.suffix(10), [.pointerUpdateStarted, .pointerUpdateFinished,
            .windowDisplayStarted, .windowDisplayFinished, .focusStarted, .windowKeyStarted,
            .windowKeyFinished, .focusFinished, .overlayFinished, .windowOrdered])

        XCTAssertTrue(controller.isPresented)
        XCTAssertEqual(controller.panels.count, 2)
        XCTAssertEqual(controller.panels[0].frame, CGRect(x: 0, y: 0, width: 200, height: 100))
        XCTAssertEqual(controller.panels[1].frame, CGRect(x: 200, y: -50, width: 300, height: 150))
        XCTAssertEqual(controller.panels[0].level, .screenSaver)
        XCTAssertTrue(controller.panels[0].collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(controller.panels[0].collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(controller.panels[0].canBecomeKey)
        XCTAssertFalse(controller.panels[0].canBecomeMain)
        XCTAssertEqual(controller.viewUnderPointer()?.display.id, 2)
        XCTAssertEqual(controller.views[1].selection.pointer, CGPoint(x: 50, y: 20), "The loupe shows at once")

        // A missing target never commits another display.
        controller.selectFullScreen(displayID: 999)
        XCTAssertTrue(events.isEmpty)
        controller.selectFullScreen(displayID: 2)
        XCTAssertEqual(controller.views[1].selection.rect, CGRect(x: 0, y: 0, width: 300, height: 150))

        // An outside click on the other display keeps the crop. A drag transfers it.
        pointer = CGPoint(x: 10, y: 10)
        let first = controller.views[0]
        first.mouseDown(at: CGPoint(x: 10, y: 10), clickCount: 1)
        first.mouseDragged(to: CGPoint(x: 12, y: 11))
        first.mouseUp(at: CGPoint(x: 12, y: 11))
        XCTAssertNil(first.selection.rect)
        XCTAssertEqual(controller.views[1].selection.rect, controller.views[1].bounds)
        XCTAssertEqual(events, [.committed])

        first.mouseDown(at: CGPoint(x: 10, y: 10), clickCount: 1)
        first.mouseDragged(to: CGPoint(x: 60, y: 40))
        first.mouseUp(at: CGPoint(x: 60, y: 40))
        XCTAssertNil(controller.views[1].selection.rect)
        controller.selectFullScreen(displayID: 1)
        XCTAssertEqual(first.selection.rect, CGRect(x: 0, y: 0, width: 200, height: 100),
                       "The display that has the selection")

        controller.views[1].selectAll()
        controller.views[1].handleKeyDown(Key.returnKey, modifiers: [])
        controller.views[1].pointerMoved(to: CGPoint(x: 5, y: 5))
        controller.views[1].clearSelection()
        controller.views[1].pointerMoved(to: CGPoint(x: 5, y: 5))
        controller.views[1].handleFlagsChanged(.shift)
        controller.views[1].handleKeyDown(Key.escape, modifiers: [])

        XCTAssertEqual(events, [
            .committed, .committed, .committed, .committed,
            .finish(.copy, displayID: 2, rect: CGRect(x: 200, y: 0, width: 300, height: 150)),
            .colorPicked("#000000"), .cancelled
        ])
    }

    func testControllerPreservesHeldShortcutModifiersAcrossOverlayPresentation() {
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 100 }, pointerLocation: { .zero },
                                                     modifierFlags: { [.command, .shift] })
        var events: [ScreenshotOverlayEvent] = []
        controller.present(snapshot()) { events.append($0) }
        defer { controller.dismiss() }

        let view = controller.views[0]
        view.handleFlagsChanged(.shift)
        XCTAssertTrue(events.isEmpty)
        view.handleFlagsChanged([])
        view.handleFlagsChanged(.shift)
        XCTAssertEqual(events, [.colorPicked("#000000")])
    }

    func testDismissClosesEverythingAndStopsEvents() {
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 100 }, pointerLocation: { .zero })
        var events: [ScreenshotOverlayEvent] = []
        controller.present(snapshot()) { events.append($0) }
        let panels = controller.panels
        let view = controller.views[0]

        controller.dismiss()

        XCTAssertFalse(controller.isPresented)
        XCTAssertTrue(controller.views.isEmpty)
        XCTAssertTrue(panels.allSatisfy { !$0.isVisible && $0.contentView == nil })
        view.handleKeyDown(Key.escape, modifiers: [])
        XCTAssertTrue(events.isEmpty)
        controller.selectFullScreen(displayID: 1)
        controller.dismiss()
    }

    func testPresentingAgainReplacesOldContentAndReusesThePanels() {
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 100 }, pointerLocation: { .zero })
        var oldEvents = 0, newEvents = 0
        controller.present(snapshot()) { _ in oldEvents += 1 }
        let old = controller.panels, oldViews = controller.views
        controller.present(snapshot()) { _ in newEvents += 1 }
        defer { controller.dismiss() }

        XCTAssertEqual(controller.panels.count, 2)
        XCTAssertTrue(controller.panels[0] === old[0] && controller.panels[1] === old[1])
        XCTAssertTrue(old.allSatisfy(\.isVisible))
        XCTAssertFalse(controller.views[0] === oldViews[0])
        oldViews[0].handleKeyDown(Key.escape, modifiers: [])
        XCTAssertEqual(oldEvents, 0)
        XCTAssertEqual(newEvents, 0)
        controller.views[0].handleKeyDown(Key.escape, modifiers: [])
        XCTAssertEqual(newEvents, 1)
    }

    // MARK: Toast and guide

    func testToastContent() {
        let url = URL(fileURLWithPath: "/Users/me/Desktop/Shot.png")
        XCTAssertEqual(ScreenshotToastController.content(for: .copied).message, L("screenshot.toast.copied"))
        let saved = ScreenshotToastController.content(for: .saved(url))
        XCTAssertEqual(saved.message, L("screenshot.toast.saved", "Desktop"))
        XCTAssertEqual(saved.revealURL, url)
        let fallback = ScreenshotToastController.content(for: .savedAsCopy(reason: "disk full"))
        XCTAssertTrue(fallback.isError)
        XCTAssertTrue(fallback.message.contains("disk full"))
        XCTAssertTrue(ScreenshotToastController.content(for: .colorCopied("#ABCDEF")).message.contains("#ABCDEF"))
        XCTAssertEqual(ScreenshotToastController.content(for: .busy).message, L("screenshot.toast.busy"))
        XCTAssertTrue(ScreenshotToastController.content(for: .failed).isError)
        XCTAssertEqual(ScreenshotToastController.content(for: .scrollLimitReached).message,
                       L("screenshot.toast.scrollLimit"))
        XCTAssertFalse(ScreenshotToastController.content(for: .scrollLimitReached).isError)
        XCTAssertEqual(ScreenshotToastController.content(for: .scrollUnavailable).message,
                       L("screenshot.toast.scrollUnavailable"))
        XCTAssertTrue(ScreenshotToastController.content(for: .scrollInterrupted).isError)
        XCTAssertEqual(ScreenshotToastController.content(for: .scrollInterrupted).message,
                       L("screenshot.toast.scrollInterrupted"))
    }

    func testDismissingToastClearsTheRevealDestination() {
        var revealed: [URL] = []
        let toast = ScreenshotToastController { revealed.append($0) }
        let url = URL(fileURLWithPath: "/tmp/Shot.png")

        toast.show(.saved(url))
        XCTAssertEqual(toast.content?.revealURL, url)

        toast.show(.copied)
        toast.hide()
        XCTAssertNil(toast.content)

        XCTAssertTrue(revealed.isEmpty)
    }

    func testPermissionGuideRechecksAndRetiresActionsOnDismissal() {
        let guide = ScreenshotPermissionGuideController()
        var granted = false
        var calls: [String] = []
        guide.show(actions: .init(openSettings: { calls.append("settings") },
                                  recheck: { calls.append("recheck"); return granted },
                                  restart: { calls.append("restart") },
                                  later: { calls.append("later") }))
        defer { guide.dismiss() }

        guide.recheck()
        XCTAssertTrue(guide.model.stillMissing)
        granted = true
        guide.recheck()
        XCTAssertFalse(guide.model.stillMissing)
        XCTAssertEqual(calls, ["recheck", "recheck"])

        guide.openSettings()
        XCTAssertEqual(calls.last, "settings")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        // Showing again starts a fresh permission check.
        guide.model.stillMissing = true
        guide.show(actions: .init(openSettings: {}, recheck: { false }, restart: {}, later: {}))
        XCTAssertFalse(guide.model.stillMissing)

        guide.openSettings()
        guide.dismiss()
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        guide.recheck()
        XCTAssertFalse(guide.model.stillMissing, "No actions after dismissal")

    }

    func testRelaunchCommandPassesThePathAsAnArgument() {
        let command = ScreenshotAppRelauncher.command(bundlePath: "/Applications/Type \"flux\".app")

        XCTAssertEqual(command.executable.path, "/bin/sh")
        XCTAssertEqual(command.arguments.last, "/Applications/Type \"flux\".app")
        XCTAssertFalse(command.arguments[1].contains("Applications"))
    }

    func testWindowsAreOrderedFrontToBack() {
        let windows = (1 ... 4).map { ScreenCaptureTestSupport.window(CGWindowID($0), processID: 1) }

        let ordered = ScreenCaptureContent.ordered(windows, frontToBack: [3, 1, 3])

        XCTAssertEqual(ordered.map(\.id), [3, 1, 2, 4], "Unknown windows keep their order at the back")
    }
}
