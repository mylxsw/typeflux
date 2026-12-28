import AppKit
import SwiftUI
@testable import Typeflux
import XCTest

/// Pinned screenshots, the More menu and the movable toolbar.
@MainActor
final class ScreenshotPinTests: XCTestCase {
    private typealias Key = ScreenshotOverlayView.Key

    // MARK: Fakes

    private final class Pins: ScreenshotPinPresenting {
        private(set) var pinned: [(image: CGImage, scale: CGFloat, rect: CGRect)] = []
        var onEvent: ((ScreenshotPinEvent) -> Void)?
        var clickThroughCount = 0
        private(set) var restores = 0
        private(set) var closes = 0

        func pin(_ image: CGImage, scale: CGFloat, at rect: CGRect,
                 onEvent: @escaping (ScreenshotPinEvent) -> Void) {
            pinned.append((image, scale, rect))
            self.onEvent = onEvent
        }

        var pinCount: Int { pinned.count }
        func restoreMouse() { restores += 1 }
        func closeAll() { closes += 1 }
    }

    private final class Overlay: ScreenshotOverlayPresenting {
        var onEvent: ((ScreenshotOverlayEvent) -> Void)?
        private(set) var dismissals = 0
        func present(_ snapshot: ScreenSnapshot, onEvent: @escaping (ScreenshotOverlayEvent) -> Void) {
            self.onEvent = onEvent
        }
        func selectFullScreen(displayID: CGDirectDisplayID) {}
        func startScrollCapture() {}
        func finish(_ action: ScreenshotOutputAction) {
            onEvent?(.finish(action, displayID: 1, rect: CGRect(x: 10, y: 20, width: 50, height: 30)))
        }
        func dismiss() { dismissals += 1 }
    }

    private final class Guide: ScreenshotPermissionGuidePresenting {
        func show(actions: ScreenshotPermissionGuideActions) {}
        func dismiss() {}
    }

    private final class Toasts: ScreenshotToastPresenting {
        private(set) var shown: [ScreenshotToast] = []
        func show(_ toast: ScreenshotToast) { shown.append(toast) }
    }

    private final class Output: ScreenshotOutputting {
        private(set) var copied: [Data] = []
        private(set) var saved: [Data] = []
        var saveFails = false
        func copy(_ png: Data) -> Bool {
            copied.append(png)
            return true
        }
        func copy(text: String) {}
        func save(_ png: Data, in directory: URL, date: Date) throws -> URL {
            struct Full: LocalizedError { var errorDescription: String? { "full" } }
            if saveFails { throw Full() }
            saved.append(png)
            return directory.appendingPathComponent("shot.png")
        }
    }

    private final class LongEditor: ScreenshotLongImagePresenting {
        private(set) var presented: [(display: ScreenSnapshot.Display, screen: CGRect)] = []
        var onEvent: ((ScreenshotOverlayEvent) -> Void)?
        private(set) var options: [ScreenshotLongImageOptions] = []

        func present(_ image: ScreenSnapshot.Display, on screen: CGRect, options: ScreenshotLongImageOptions,
                     onEvent: @escaping (ScreenshotOverlayEvent) -> Void) {
            presented.append((image, screen))
            self.options.append(options)
            self.onEvent = onEvent
        }
        func dismiss() { onEvent = nil }
    }

    private let pins = Pins()
    private let overlay = Overlay()
    private let toasts = Toasts()
    private let output = Output()
    private let longEditor = LongEditor()

    private func makeCoordinator() -> ScreenshotCoordinator {
        let snapshot = ScreenSnapshot(displays: [
            .init(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 2,
                  image: ScreenCaptureTestSupport.image(width: 400, height: 200))
        ], windows: [])
        return ScreenshotCoordinator(
            capture: FakeScreenCapturer(.success(snapshot)), permission: FakeScreenCapturePermission(granted: true),
            overlay: overlay, permissionGuide: Guide(), toast: toasts, output: output,
            saveDirectory: { URL(fileURLWithPath: "/tmp/shots") },
            encode: { image, scale in Data("\(image.width)x\(image.height)@\(Int(scale))".utf8) },
            longImageEditor: longEditor, pins: pins
        )
    }

    private func started(_ coordinator: ScreenshotCoordinator) async {
        coordinator.start()
        await coordinator.pendingTask?.value
        overlay.onEvent?(.committed)
    }

    // MARK: Pin state

    func testZoomOpacityAndTheFrameKeepItsTopLeftCorner() {
        var state = ScreenshotPinState()
        XCTAssertEqual(state.zoomLabel, "100%")
        state.zoom(by: -3)
        XCTAssertEqual(state.zoom, 0.7, accuracy: 0.0001)
        state.zoom(by: -20)
        XCTAssertEqual(state.zoom, 0.1, "Not smaller than 10 %")
        state.zoom(by: 100)
        XCTAssertEqual(state.zoom, 4)
        state.zoom = 1

        state.scroll(by: 24, precise: true, adjustsOpacity: false)
        XCTAssertEqual(state.zoom, 1.2, accuracy: 0.0001, "Two steps of trackpad scrolling")
        state.scroll(by: -0.5, precise: false, adjustsOpacity: false)
        XCTAssertEqual(state.zoom, 1.1, accuracy: 0.0001, "A notch is a step")
        state.scroll(by: 0, precise: false, adjustsOpacity: false)
        XCTAssertEqual(state.zoom, 1.1, accuracy: 0.0001)
        state.scroll(by: -3, precise: false, adjustsOpacity: true)
        XCTAssertEqual(state.opacity, 0.9, accuracy: 0.0001, "⌥ changes the opacity")
        state.changeOpacity(by: -20)
        XCTAssertEqual(state.opacity, 0.2)

        state.zoom = 0.5
        let frame = state.frame(keepingTopLeftOf: CGRect(x: 100, y: 500, width: 400, height: 200),
                                imageSize: CGSize(width: 400, height: 200))
        XCTAssertEqual(frame, CGRect(x: 100, y: 600, width: 200, height: 100))
        XCTAssertEqual(state.zoomLabel, "50%")
    }

    // MARK: Coordinator

    func testPinningHandsTheRenderedImageToThePinsAndEndsTheSession() async throws {
        let sut = makeCoordinator()
        await started(sut)
        overlay.finish(.pin)
        XCTAssertEqual(sut.state, .idle)
        let pinned = try XCTUnwrap(pins.pinned.first)
        XCTAssertEqual(pinned.rect, CGRect(x: 10, y: 20, width: 50, height: 30))
        XCTAssertEqual(pinned.scale, 2)
        XCTAssertEqual(pinned.image.width, 100, "The region at the display's pixels")

        // The pin's copy and save work after the session ended.
        pins.onEvent?(.copy(pinned.image, scale: 2))
        await sut.pinTask?.value
        pins.onEvent?(.save(pinned.image, scale: 2))
        await sut.pinTask?.value
        XCTAssertEqual(output.copied.count, 1)
        XCTAssertEqual(output.saved.count, 1)
        XCTAssertEqual(toasts.shown, [.copied, .saved(URL(fileURLWithPath: "/tmp/shots/shot.png"))])

        // Marking up again opens the long image editor on the pin's screen.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        pins.onEvent?(.edit(pinned.image, scale: 2, screen: screen))
        XCTAssertEqual(sut.state, .editingLongImage)
        XCTAssertEqual(longEditor.presented.first?.screen, screen)
        XCTAssertEqual(longEditor.presented.first?.display.frame, CGRect(x: 0, y: 0, width: 50, height: 30))
        pins.onEvent?(.edit(pinned.image, scale: 2, screen: screen))
        XCTAssertEqual(toasts.shown.last, .busy, "Not while another screenshot is open")
        XCTAssertEqual(longEditor.presented.count, 1)

        // A long image is not pinned.
        longEditor.onEvent?(.finish(.pin, displayID: 0, rect: CGRect(x: 0, y: 0, width: 50, height: 30)))
        XCTAssertEqual(pins.pinned.count, 1)
        XCTAssertEqual(sut.state, .editingLongImage)
        longEditor.onEvent?(.finish(.copyAndSave, displayID: 0, rect: CGRect(x: 0, y: 0, width: 50, height: 30)))
        await sut.pendingTask?.value
        XCTAssertEqual(output.copied.count, 2)
        XCTAssertEqual(output.saved.count, 2, "Copied and saved")
        XCTAssertEqual(sut.state, .idle)
    }

    func testCopyAndSaveStillCopiesWhenSavingFails() async {
        let sut = makeCoordinator()
        await started(sut)
        output.saveFails = true
        overlay.finish(.copyAndSave)
        await sut.pendingTask?.value
        XCTAssertEqual(output.copied.count, 1, "Copied once, not again as the fallback")
        XCTAssertEqual(toasts.shown, [.savedAsCopy(reason: "full")])

        let failing = ScreenshotCoordinator(
            capture: FakeScreenCapturer(.failure(ScreenCaptureError.permissionDenied)),
            permission: FakeScreenCapturePermission(granted: true), overlay: overlay, permissionGuide: Guide(),
            toast: toasts, output: output, saveDirectory: { URL(fileURLWithPath: "/tmp") },
            encode: { _, _ in throw ScreenshotExportError.encodingFailed }, pins: pins
        )
        failing.handlePin(.copy(ScreenCaptureTestSupport.image(width: 4, height: 4), scale: 1))
        await failing.pinTask?.value
        XCTAssertEqual(toasts.shown.last, .failed)
    }

    private final class Scanner: ScreenshotSensitiveInfoScanning {
        func scan(_ image: CGImage) async -> [ScreenshotSensitiveFinding] {
            [ScreenshotSensitiveFinding(kind: .phone, text: "13800138000",
                                        boundingBox: CGRect(x: 0.5, y: 0.2, width: 0.05, height: 0.02))]
        }
    }

    func testToolbarPlacementAndResetAreStored() throws {
        var styles = ScreenshotToolStyles()
        styles.prefersToolbarAbove = true
        styles[.rect].color = .pink
        styles.noteRecent(.pink)
        XCTAssertEqual(try JSONDecoder().decode(ScreenshotToolStyles.self, from: JSONEncoder().encode(styles)), styles)
        styles.resetStyles()
        XCTAssertEqual(styles[.rect].color, .red)
        XCTAssertTrue(styles.prefersToolbarAbove)
        XCTAssertEqual(styles.recentColors, [.pink])
        var editor = ScreenshotAnnotationEditor(toolStyles: styles)
        XCTAssertTrue(editor.apply(.toggleToolbarPlacement))
        XCTAssertFalse(editor.toolStyles.prefersToolbarAbove)
        XCTAssertTrue(editor.apply(.resetStyles))
        for action: ScreenshotEditorToolbarModel.Action in [.pin, .copyAndSave, .toggleMoreMenu, .toggleSensitivePanel,
                                                             .dragToolbar(.zero, ended: true)] {
            XCTAssertFalse(editor.apply(action), "\(action)")
        }
    }
}
