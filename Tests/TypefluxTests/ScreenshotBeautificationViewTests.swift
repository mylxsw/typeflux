import CoreGraphics
@testable import Typeflux
import XCTest

@MainActor
final class ScreenshotBeautificationViewTests: XCTestCase {
    func testEnabledPreviewUsesPaddedCanvasAndResetUsesSourceSize() {
        let source = ScreenCaptureTestSupport.image(width: 80, height: 40, gray: 0.1)
        let preview = ScreenshotBeautificationPreview(source: source, scale: 1, settings: .init())
        XCTAssertEqual(preview.image?.width, 80)

        preview.settings.isEnabled = true
        for background in ScreenshotBeautification.Background.availableCases {
            preview.settings.background = background
            XCTAssertEqual(preview.image?.width, 176)
        }

        preview.settings = .init()
        XCTAssertFalse(preview.settings.isEnabled)
        XCTAssertEqual(preview.image?.width, 80)
    }
}
