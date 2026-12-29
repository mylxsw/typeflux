import AppKit
@testable import Typeflux
import XCTest

@MainActor
final class ScreenshotLongImageEditorTests: XCTestCase {
    func testTheToolbarStaysOnTheDisplay() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let image = CGRect(x: 48, y: 54, width: 800, height: 650)
        let inset = ScreenshotOverlayView.toolbarShadowInset
        let short = ScreenshotLongImageEditorView.toolbarFrame(size: CGSize(width: 600, height: 80), under: image,
                                                               in: bounds)
        XCTAssertEqual(short, CGRect(x: 200, y: image.maxY + ScreenshotLongImageEditorView.gap - inset,
                                     width: 600, height: 80), "Centered under the image")
        let tall = ScreenshotLongImageEditorView.toolbarFrame(size: CGSize(width: 600, height: 300), under: image,
                                                              in: bounds)
        XCTAssertEqual(tall.maxY, bounds.maxY, "Moved up just enough")
        let huge = ScreenshotLongImageEditorView.toolbarFrame(size: CGSize(width: 600, height: 900), under: image,
                                                              in: bounds)
        XCTAssertEqual(huge.minY, bounds.minY, "Never above the display")
    }

    // MARK: Minimap and clip view

    func testMinimapGeometry() {
        let bounds = CGRect(x: 0, y: 0, width: 72, height: 412)
        let size = CGSize(width: 600, height: 6000)
        let frame = ScreenshotLongImageMinimapView.imageFrame(imageSize: size, in: bounds)
        // Limited by the height: 400 tall, 40 wide, centered.
        XCTAssertEqual(frame, CGRect(x: 16, y: 6, width: 40, height: 400))
        XCTAssertEqual(ScreenshotLongImageMinimapView.imagePoint(for: CGPoint(x: 36, y: 206), imageSize: size,
                                                                in: bounds), CGPoint(x: 300, y: 3000))
        XCTAssertEqual(ScreenshotLongImageMinimapView.imagePoint(for: CGPoint(x: -5, y: 900), imageSize: size,
                                                                in: bounds), CGPoint(x: 0, y: 6000))
        XCTAssertEqual(ScreenshotLongImageMinimapView.viewportFrame(visible: CGRect(x: 0, y: 1500, width: 600, height: 600),
                                                                   imageSize: size, in: bounds),
                       CGRect(x: 16, y: 106, width: 40, height: 40))
        XCTAssertEqual(ScreenshotLongImageMinimapView.imageFrame(imageSize: .zero, in: bounds), .zero)
        XCTAssertNil(ScreenshotLongImageMinimapView.imagePoint(for: .zero, imageSize: .zero, in: bounds))
        XCTAssertEqual(ScreenshotLongImageMinimapView.viewportFrame(visible: CGRect(x: 0, y: 9000, width: 10, height: 10),
                                                                   imageSize: size, in: bounds), .zero)
        // A short, wide image is limited by the width.
        XCTAssertEqual(ScreenshotLongImageMinimapView.imageFrame(imageSize: CGSize(width: 600, height: 60), in: bounds),
                       CGRect(x: 6, y: 6, width: 60, height: 6))
    }
}
