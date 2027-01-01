@testable import Typeflux
import XCTest

/// ⇧-click ranges, ⇧-drag marquee picks and their interaction with ⌘-click picks.
final class ClipboardShiftSelectionTests: XCTestCase {
    private var model: ClipboardPanelModel!
    private var stitched: [[URL]] = []

    override func setUp() {
        super.setUp()
        stitched = []
        model = ClipboardPanelModel()
        model.fileExists = { _ in true }
        model.onStitch = { [unowned self] urls in stitched.append(urls) }
    }

    private let entries = [
        ClipboardTestSupport.entry(.image, imagePath: "/tmp/a.png"),
        ClipboardTestSupport.entry(.text, text: "words"),
        ClipboardTestSupport.entry(.image, imagePath: "/tmp/b.png"),
        ClipboardTestSupport.entry(.images, filePaths: ["/tmp/c.jpg", "/tmp/notes.txt", "/tmp/d.heic"]),
        ClipboardTestSupport.entry(.image, imagePath: "/tmp/e.png")
    ]

    private func pickedIndices() -> [Int] {
        model.stitchSelection.compactMap { id in entries.firstIndex { $0.id == id } }
    }

    func testShiftClickSelectsTheRangeFromTheClickedAnchor() {
        model.reset(entries: entries)
        model.select(index: 2)
        model.extendStitch(to: 4)
        XCTAssertEqual(pickedIndices(), [2, 3, 4])
        XCTAssertEqual(model.stitchOrder(of: entries[2]), 1)
        XCTAssertEqual(model.stitchOrder(of: entries[4]), 3)
        XCTAssertEqual(model.stitchURLs.map(\.lastPathComponent), ["b.png", "c.jpg", "d.heic", "e.png"])
    }

    func testAnotherShiftClickReplacesThePreviousRange() {
        model.reset(entries: entries)
        model.select(index: 2)
        model.extendStitch(to: 4)
        XCTAssertEqual(pickedIndices(), [2, 3, 4])
        model.extendStitch(to: 0)
        XCTAssertEqual(pickedIndices(), [0, 2], "Text rows are skipped and the old range is replaced")
        model.extendStitch(to: 3)
        XCTAssertEqual(pickedIndices(), [2, 3], "The anchor stays fixed, so the next range replaces the previous one")
    }

    func testShiftClickKeepsPicksMadeBeforeTheRange() {
        model.reset(entries: entries)
        model.toggleStitch(at: 4)
        model.select(index: 2)
        model.extendStitch(to: 0)
        XCTAssertEqual(pickedIndices(), [4, 0, 2])
        model.extendStitch(to: 4)
        XCTAssertEqual(pickedIndices(), [4, 2, 3], "The earlier ⌘ pick is not duplicated by the range")
    }

    func testShiftClickWithoutAClickedAnchorStartsAtTheSelectedRow() {
        model.reset(entries: entries)
        model.extendStitch(to: 3)
        XCTAssertEqual(pickedIndices(), [0, 2, 3])

        model.reset(entries: entries)
        model.select(index: 1)
        XCTAssertNil(model.stitchAnchorID)
        model.extendStitch(to: 3)
        XCTAssertEqual(pickedIndices(), [3])
    }

    func testShiftClickSkipsMissingImages() {
        model.fileExists = { $0 != "/tmp/b.png" }
        model.reset(entries: entries)
        model.select(index: 0)
        model.extendStitch(to: 4)
        XCTAssertEqual(pickedIndices(), [0, 3, 4])
    }

    func testShiftRangeIsCappedAtTheStitchLimit() {
        let many = (0 ..< ScreenshotStitchModel.maxItems + 2).map {
            ClipboardTestSupport.entry(.image, imagePath: "/tmp/\($0).png")
        }
        model.reset(entries: many)
        model.select(index: 0)
        model.extendStitch(to: many.count - 1)
        XCTAssertEqual(model.stitchSelection.count, ScreenshotStitchModel.maxItems)
        XCTAssertEqual(model.stitchSelection, many.prefix(ScreenshotStitchModel.maxItems).map(\.id))
    }

    func testMarqueePicksEveryImageItTouches() {
        model.reset(entries: entries)
        let frames: [Int: ClosedRange<CGFloat>] = [
            0: 0 ... 80, 1: 90 ... 170, 2: 180 ... 260, 3: 270 ... 350, 4: 360 ... 440
        ]
        model.selectStitch(overlapping: frames, span: 70 ... 190)
        XCTAssertEqual(pickedIndices(), [0, 2])
        XCTAssertEqual(model.stitchAnchorID, entries[0].id, "The first touched image becomes the anchor")
        model.selectStitch(overlapping: frames, span: 250 ... 370)
        XCTAssertEqual(pickedIndices(), [2, 3, 4], "A second marquee replaces the first")
    }

    func testMarqueeKeepsPicksMadeBeforeIt() {
        model.reset(entries: entries)
        model.toggleStitch(at: 2)
        model.select(index: 4)
        let frames: [Int: ClosedRange<CGFloat>] = [
            0: 0 ... 80, 1: 90 ... 170, 2: 180 ... 260, 3: 270 ... 350, 4: 360 ... 440
        ]
        model.selectStitch(overlapping: frames, span: 60 ... 190)
        XCTAssertEqual(pickedIndices(), [2, 0])
        model.selectStitch(overlapping: frames, span: 250 ... 440)
        XCTAssertEqual(pickedIndices(), [2, 3, 4])
    }

    func testPlainClickAndResetClearTheRangeBase() {
        model.reset(entries: entries)
        model.select(index: 0)
        model.extendStitch(to: 3)
        XCTAssertNotNil(model.stitchRangeBase)
        model.select(index: 4)
        XCTAssertNil(model.stitchRangeBase)
        XCTAssertEqual(model.stitchAnchorID, entries[4].id)
        model.extendStitch(to: 2)
        XCTAssertEqual(pickedIndices(), [0, 2, 3, 4], "After a plain click the range starts at the new anchor")

        model.reset(entries: entries)
        XCTAssertNil(model.stitchAnchorID)
        XCTAssertNil(model.stitchRangeBase)
    }

    func testClearingAndStitchingDropTheRangeState() {
        model.reset(entries: entries)
        model.select(index: 0)
        model.extendStitch(to: 2)
        XCTAssertTrue(model.stitchPicked(fallback: nil))
        XCTAssertEqual(stitched.last?.map(\.lastPathComponent), ["a.png", "b.png"])
        XCTAssertTrue(model.stitchSelection.isEmpty)
        XCTAssertNil(model.stitchAnchorID)
        XCTAssertNil(model.stitchRangeBase)

        model.select(index: 2)
        model.extendStitch(to: 4)
        model.clearStitchSelection()
        XCTAssertTrue(model.stitchSelection.isEmpty)
        XCTAssertNil(model.stitchAnchorID)
        XCTAssertNil(model.stitchRangeBase)
    }

    func testFilteringClearsTheRangeBaseButKeepsAVisibleAnchor() {
        model.reset(entries: entries)
        model.select(index: 0)
        model.extendStitch(to: 2)
        model.selectCategory(.screenshot)
        XCTAssertNil(model.stitchRangeBase)
        XCTAssertEqual(model.stitchAnchorID, entries[0].id)
        XCTAssertEqual(model.visibleEntries.map(\.id), [0, 2, 3, 4].map { entries[$0].id })
    }
}
