import AppKit
@testable import Typeflux
import UniformTypeIdentifiers
import XCTest

/// Opened images in the long image editor: the crop tool, the leave card, the source's options and keys.
@MainActor
final class ScreenshotImageEditTests: XCTestCase {
    func testEditSourceOptions() {
        let file = ScreenshotEditSource.file(URL(fileURLWithPath: "/Users/me/Pictures/chat.jpg"), .jpeg)
            .options(home: "/Users/me")
        XCTAssertEqual(file.title, "chat.jpg")
        XCTAssertEqual(file.detail, "~/Pictures")
        XCTAssertTrue(file.allowsCrop && file.savesCopy && file.canReplaceOriginal && file.canAddToStitch)
        XCTAssertFalse(file.showsBack)
        let gif = ScreenshotEditSource.file(URL(fileURLWithPath: "/tmp/a.gif"), .gif).options(home: "/Users/me")
        XCTAssertFalse(gif.canReplaceOriginal)
        XCTAssertEqual(gif.detail, "/tmp")
        XCTAssertFalse(ScreenshotEditSource.file(URL(fileURLWithPath: "/a.png"), nil).options().canReplaceOriginal)
        let clipboard = ScreenshotEditSource.clipboard.options()
        XCTAssertEqual(clipboard.title, L("screenshot.edit.clipboardImage"))
        XCTAssertFalse(clipboard.savesCopy)
        XCTAssertTrue(clipboard.canAddToStitch)
        let stitch = ScreenshotEditSource.stitch(count: 3, mode: .gap).options()
        XCTAssertTrue(stitch.showsBack)
        XCTAssertFalse(stitch.canAddToStitch)
        XCTAssertEqual(stitch.detail, L("screenshot.stitch.resultDetail", 3, L("screenshot.stitch.mode.gap")))
        XCTAssertEqual(ScreenshotEditSource.abbreviated("/Users/me", home: "/Users/me"), "~")
        XCTAssertEqual(ScreenshotEditSource.abbreviated("/Users/meow/x", home: "/Users/me"), "/Users/meow/x")
        XCTAssertEqual(ScreenshotEditSource.abbreviated("/x", home: ""), "/x")
        XCTAssertEqual([ScreenshotEditSource.clipboard, .stitch(count: 1, mode: .seamless)].map(\.analyticsName),
                       ["clipboard", "stitch"])
    }

    func testOpenRequestRoundTrips() throws {
        let request = FeatureScreenshotOpenRequest(urls: [URL(fileURLWithPath: "/a b/c.png")], intent: .stitch,
                                                   fromClipboard: true)
        XCTAssertEqual(request.command.action, FeatureScreenshotOpenRequest.action)
        XCTAssertEqual(request.command.destination, .screenshot)
        let decoded = try JSONDecoder().decode(FeatureScreenshotOpenRequest.self, from: request.command.payload)
        XCTAssertEqual(decoded, request)
        XCTAssertEqual(decoded.urls.first?.path, "/a b/c.png")
    }

}
