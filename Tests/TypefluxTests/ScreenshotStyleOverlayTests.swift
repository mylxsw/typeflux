import AppKit
import SwiftUI
@testable import Typeflux
import XCTest

/// The color panel, the eyedropper and the tool styles in the region overlay and the long image editor.
@MainActor
final class ScreenshotStyleOverlayTests: XCTestCase {
    private typealias Key = ScreenshotOverlayView.Key

    static func twoColorImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return context.makeImage()!
    }

    func testADisplayThatIsNotMarkedUpNeverOverwritesTheStyles() {
        let store = ScreenshotToolStyleStore()
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 100 }, pointerLocation: { .zero },
                                                     toolStyles: store)
        controller.present(ScreenSnapshot(displays: [
            .init(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 200, height: 100)),
            .init(id: 2, frame: CGRect(x: 200, y: 0, width: 200, height: 100), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 200, height: 100))
        ], windows: [])) { _ in }
        defer { controller.dismiss() }
        let first = controller.views[0], second = controller.views[1]
        first.mouseDown(at: CGPoint(x: 10, y: 10), clickCount: 1)
        first.mouseDragged(to: CGPoint(x: 150, y: 80))
        first.mouseUp(at: CGPoint(x: 150, y: 80))
        first.toolbarModel.perform(.tool(.rect))
        first.toolbarModel.perform(.color(.purple))
        XCTAssertEqual(store.styles[.rect].color, .purple)

        second.pointerMoved(to: CGPoint(x: 50, y: 50))
        XCTAssertEqual(store.styles[.rect].color, .purple, "The other display's old styles stay out of the store")

        // Framing on the other display: it starts from the styles just picked.
        first.toolbarModel.perform(.tool(.rect))
        second.mouseDown(at: CGPoint(x: 10, y: 10), clickCount: 1)
        second.mouseDragged(to: CGPoint(x: 150, y: 80))
        second.mouseUp(at: CGPoint(x: 150, y: 80))
        XCTAssertEqual(second.editor.toolStyles[.rect].color, .purple)
        second.adoptStoredStyles()
        XCTAssertEqual(second.editor.toolStyles[.rect].color, .purple, "Nothing new to take")
    }
}
