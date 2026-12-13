import CoreGraphics
import ImageIO
@testable import Typeflux
import XCTest

extension ScreenshotCoordinatorTests {
    func testFullScreenWaitsForPointerDisplayAfterAnotherDisplayArrives() async throws {
        let capture = ProgressiveCapturer()
        capture.result.displays[1].frame.origin = CGPoint(x: -300, y: -150)
        capture.result.displays[1].image = ScreenCaptureTestSupport.image(width: 300, height: 150, gray: 1)
        let secondary = capture.result.displays[1]
        let sut = makeCoordinator(capturer: capture, encode: { try ScreenshotImageExporter.png($0, scale: $1) })
        sut.displayTargets = { (2, [1, 2]) }
        sut.start(mode: .fullScreen)
        try await SettingsBehaviorTestSupport.wait { capture.continuation != nil }
        XCTAssertEqual(sut.state, .selecting)
        XCTAssertTrue(overlay.fullScreenDisplayIDs.isEmpty)

        capture.receive?(.init(displays: [secondary], windows: []))
        capture.continuation?.resume()
        await sut.pendingTask?.value

        XCTAssertEqual(overlay.fullScreenDisplayIDs, [2])
        XCTAssertEqual(sut.state, .editing)
        XCTAssertTrue(toasts.shown.isEmpty)
        overlay.onEvent?(.finish(.copyAndSave, displayID: 2, rect: secondary.frame))
        await sut.pendingTask?.value

        let copied = try XCTUnwrap(output.copied.first)
        XCTAssertEqual(output.saved.map(\.png), [copied])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(copied as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 300)
        XCTAssertEqual(image.height, 150)
        let pixels = try XCTUnwrap(ScreenshotMosaicEffects.Pixels(image, space: CGColorSpaceCreateDeviceRGB()))
        XCTAssertEqual(Array(pixels.bytes.prefix(4)), [255, 255, 255, 255])
    }

    func testFullScreenFailureLeavesAvailableDisplayEditableWithoutSelectingIt() async throws {
        let capture = ProgressiveCapturer()
        capture.missingSecondary = true
        let sut = makeCoordinator(capturer: capture)
        sut.displayTargets = { (2, [1, 2]) }
        sut.start(mode: .fullScreen)
        try await SettingsBehaviorTestSupport.wait { capture.continuation != nil }
        capture.continuation?.resume()
        await sut.pendingTask?.value

        XCTAssertEqual(sut.state, .selecting)
        XCTAssertEqual(sut.snapshot?.displays.map(\.id), [1])
        XCTAssertTrue(overlay.fullScreenDisplayIDs.isEmpty)
        XCTAssertEqual(toasts.shown, [.displayUnavailable])
    }

    func testRegionKeepsPrimaryWhenNonpreferredDisplayIsUnavailable() async throws {
        let capture = ProgressiveCapturer()
        capture.missingSecondary = true
        let sut = makeCoordinator(capturer: capture)
        sut.displayTargets = { (1, [1, 2]) }
        sut.start(mode: .region)
        try await SettingsBehaviorTestSupport.wait { capture.continuation != nil }
        capture.continuation?.resume()
        await sut.pendingTask?.value

        XCTAssertEqual(sut.state, .selecting)
        XCTAssertEqual(sut.snapshot?.displays.map(\.id), [1])
        XCTAssertTrue(overlay.fullScreenDisplayIDs.isEmpty)
        XCTAssertEqual(toasts.shown, [.displayUnavailable])
    }

    func testLateSecondaryAfterPartialTimeoutDoesNotReplaceTheWorkingDisplay() async throws {
        let capture = ProgressiveCapturer()
        let sut = makeCoordinator(capturer: capture)
        sut.displayTargets = { (1, [1, 2]) }
        sut.captureTimeout = .milliseconds(300)
        sut.start()
        try await SettingsBehaviorTestSupport.wait { capture.continuation != nil }
        try await SettingsBehaviorTestSupport.wait { toasts.shown == [.displayUnavailable] }

        capture.receive?(.init(displays: [Self.snapshot().displays[1]], windows: []))
        capture.continuation?.resume()
        await sut.pendingTask?.value

        XCTAssertEqual(sut.state, .selecting)
        XCTAssertEqual(sut.snapshot?.displays.map(\.id), [1])
        XCTAssertTrue(overlay.appended.isEmpty)
    }
}
