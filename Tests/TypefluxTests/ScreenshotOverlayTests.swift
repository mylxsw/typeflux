@testable import Typeflux
import XCTest

@MainActor
final class ScreenshotOverlayTests: XCTestCase {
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

    // MARK: Toast and relaunch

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
