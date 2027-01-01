import XCTest
@testable import Typeflux

final class ClipboardPanelNumberShortcutTests: XCTestCase {

    @MainActor
    func testNumberShortcutsFollowMixedSearchResultsAndTheRestoredTab() {
        let model = ClipboardPanelModel()
        model.reset(entries: [
            ClipboardTestSupport.entry(.voice, text: "voice match"),
            ClipboardTestSupport.entry(.text, text: "unrelated"),
            ClipboardTestSupport.entry(.text, text: "text match")
        ])
        var pasted: [String] = []
        model.onAction = { action, entry in
            XCTAssertEqual(action, .paste)
            pasted.append(entry.title)
        }
        model.selectCategory(.voice)
        model.query = "match"

        XCTAssertEqual(model.shortcutNumber(at: 0), 5)
        XCTAssertEqual(model.shortcutNumber(at: 1), 6)
        XCTAssertNil(model.shortcutNumber(at: 2))
        model.quickPaste(number: 5)
        model.quickPaste(number: 6)
        model.quickPaste(number: 9)
        XCTAssertEqual(pasted, ["voice match", "text match"])

        model.query = ""
        model.quickPaste(number: 5)
        XCTAssertEqual(pasted, ["voice match", "text match", "voice match"])
        model.selectCategory(.snippet)
        XCTAssertNil(model.shortcutNumber(at: 0))
        model.quickPaste(number: 5)
        XCTAssertEqual(pasted, ["voice match", "text match", "voice match"])
    }

    @MainActor
    func testNumbersFollowTheFirstVisibleEntry() {
        let model = ClipboardPanelModel()
        model.reset(entries: (1 ... 40).map { ClipboardTestSupport.entry(.text, text: "Row \($0)") })
        var pasted: [String] = []
        model.onAction = { _, entry in pasted.append(entry.title) }
        XCTAssertEqual(model.firstVisibleIndex, 0)
        let first = 10
        model.updateFirstVisibleIndex(first)
        XCTAssertNil(model.shortcutNumber(at: first - 1))
        XCTAssertEqual((0..<5).map { model.shortcutNumber(at: first + $0) }, [5, 6, 7, 8, 9])
        XCTAssertNil(model.shortcutNumber(at: first + 5))

        for number in [Int.min, 0, 1, 2, 3, 4, 10, Int.max] {
            model.quickPaste(number: number)
        }
        XCTAssertTrue(pasted.isEmpty)
        for number in 5...9 {
            model.quickPaste(number: number)
        }
        XCTAssertEqual(pasted, (1...5).map { "Row \(first + $0)" })

        // A new search starts numbering from the top again.
        model.query = "Row"
        XCTAssertEqual(model.firstVisibleIndex, 0)
        XCTAssertEqual(model.shortcutNumber(at: 0), 5)
    }
}
