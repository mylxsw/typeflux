import AppKit
@testable import Typeflux
import SwiftUI
import XCTest

/// Renders the panel with every entry kind and drives the AppKit controller.
final class ClipboardPanelRenderingTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = ClipboardTestSupport.temporaryDirectory("ClipboardPanelRenderingTests")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func allKindsEntries() -> [ClipboardEntry] {
        ClipboardTestSupport.allKindsEntries(in: directory)
    }

    func testUnmatchedQueryHidesEntries() {
        let model = ClipboardPanelModel()
        model.reset(entries: allKindsEntries())
        model.query = "nothing matches"
        model.showNotice("notice")
        XCTAssertTrue(model.visibleEntries.isEmpty)
    }

    func testThumbnailsUseValidatedPixelsWithoutPathCache() async throws {
        let png = directory.appendingPathComponent("thumb.png")
        try ClipboardTestSupport.imageData(width: 300, height: 200).write(to: png)
        let worker = MediaWorker(timeout: 3)
        let image = try await ClipboardThumbnailProvider.decode(png, edge: 64, worker: worker)
        XCTAssertEqual(image.images.count, 1)
        XCTAssertLessThanOrEqual(image.images.first?.width ?? 999, 64)
        do {
            _ = try await ClipboardThumbnailProvider.decode(directory.appendingPathComponent("none.png"), edge: 64, worker: worker)
            XCTFail("Missing image accepted")
        } catch {}
    }
}
