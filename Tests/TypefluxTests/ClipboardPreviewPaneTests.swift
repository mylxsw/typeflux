import AppKit
import ImageIO
@testable import Typeflux
import SwiftUI
import XCTest

/// Preview content, shortcut handling, and filtering cost for a large history.
final class ClipboardPreviewPaneTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = ClipboardTestSupport.temporaryDirectory("ClipboardPreviewPaneTests")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testDetailRowsDescribeTheEntry() {
        let text = ClipboardTestSupport.entry(.text, text: "hello", sourceAppName: "Notes")
        let textRows = ClipboardPreviewPane.detailRows(for: text, info: nil)
        XCTAssertEqual(textRows.map(\.label), [
            L("clipboard.preview.type"), L("clipboard.preview.source"),
            L("clipboard.preview.copiedAt"), L("clipboard.preview.size")
        ])
        XCTAssertEqual(textRows.first?.value, [L("clipboard.kind.text"), L("clipboard.entry.characters", 5)].joined(separator: " · "))
        XCTAssertEqual(textRows.last?.value, L("clipboard.entry.characters", 5))

        let voice = ClipboardTestSupport.entry(.voice, text: "spoken")
        XCTAssertEqual(ClipboardPreviewPane.detailRows(for: voice, info: nil)[1].value, "Typeflux")

        let image = ClipboardTestSupport.entry(
            .image, imagePath: "/tmp/a.png", imagePixelSize: CGSize(width: 1400, height: 1116), byteSize: 254_000,
            sourceAppName: "ChatGPT"
        )
        let imageRows = ClipboardPreviewPane.detailRows(for: image, info: nil)
        XCTAssertEqual(imageRows.first?.value, "PNG · 1400×1116")
        XCTAssertEqual(imageRows.last?.label, L("clipboard.preview.size"))

        let pdf = ClipboardTestSupport.entry(.pdf, filePaths: ["/tmp/report.pdf"], byteSize: 2048)
        let pdfRows = ClipboardPreviewPane.detailRows(for: pdf, info: ClipboardMediaInfo(pageCount: 3))
        XCTAssertEqual(pdfRows.first?.value, ["PDF", L("clipboard.preview.pages", 3)].joined(separator: " · "))
        XCTAssertEqual(pdfRows.last, .init(label: L("clipboard.preview.location"), value: "/tmp/report.pdf"))
        XCTAssertFalse(pdfRows.map(\.label).contains(L("clipboard.preview.source")))
    }

    func testPreviewTextIsCutForVeryLongClips() {
        XCTAssertEqual(ClipboardPreviewPane.previewText("short"), "short")
        let wide = String(repeating: "字", count: 8000)
        XCTAssertEqual(ClipboardPreviewPane.previewText(wide), wide, "Long in bytes but not in characters")
        let long = String(repeating: "a", count: 25000)
        let cut = ClipboardPreviewPane.previewText(long)
        XCTAssertEqual(cut.count, 20001)
        XCTAssertTrue(cut.hasSuffix("…"))
    }

    @MainActor
    func testPreviewShortcutTogglesTheModel() throws {
        let suite = "ClipboardPreviewPane.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = ClipboardPanelController(settingsStore: SettingsStore(defaults: defaults))
        defer { controller.dismiss() }
        let model = ClipboardPanelModel()
        model.reset(entries: (1 ... 3).map { ClipboardTestSupport.entry(.text, text: "item \($0)") })
        controller.present(model)
        let panel = try XCTUnwrap(controller.presentedWindow)
        XCTAssertFalse(model.showsPreview)

        let toggle = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\\",
            charactersIgnoringModifiers: "\\", isARepeat: false, keyCode: 42
        ))
        XCTAssertTrue(controller.handleKeyDown(toggle))
        XCTAssertTrue(model.showsPreview)
        XCTAssertTrue(controller.handleKeyDown(toggle))
        XCTAssertFalse(model.showsPreview)
    }

    @Sendable private static func snapshotThumbnail(_ url: URL, edge: CGFloat) async throws -> AskFilePreviewPDF.Result {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: edge] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return .init(images: [image], numbers: [], pages: 1)
    }

    /// 2000 entries: filtering and rebuilding rows on a keystroke stays far below a frame budget's
    /// worth of work per operation on CI hardware; the bound is generous to avoid flakiness.
    func testFilteringALargeHistoryIsFast() {
        let now = Date()
        let entries = (0 ..< 2000).map { index in
            ClipboardTestSupport.entry(
                .text, date: now.addingTimeInterval(-Double(index) * 600),
                text: "Clipboard entry number \(index) " + String(repeating: "lorem ipsum ", count: 20),
                sourceAppName: index.isMultiple(of: 3) ? "Safari" : "Notes"
            )
        }
        let model = ClipboardPanelModel()
        model.reset(entries: entries)
        XCTAssertEqual(model.rows.count, 2000)

        let start = Date()
        for query in ["n", "nu", "num", "numb", "number 1", "safari", ""] {
            model.query = query
        }
        for _ in 0 ..< 200 {
            model.moveSelection(by: 1)
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(model.selectedIndex, 200)
        XCTAssertLessThan(elapsed, 1.0, "7 searches and 200 moves over 2000 entries took \(elapsed)s")
    }
}
