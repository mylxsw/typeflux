import AppKit
import XCTest
@testable import Typeflux

final class ClipboardPanelNumberShortcutTests: XCTestCase {

    @MainActor
    func testNumberShortcutsResolveWithinTheFilteredCategory() {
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
        model.query = "match"

        func command(for number: String, flags: NSEvent.ModifierFlags = .command) -> ClipboardPanelKeyCommand? {
            ClipboardPanelKeyCommand.command(keyCode: 19, modifiers: flags, characters: number,
                                             queryIsEmpty: model.query.isEmpty, hasTextSelection: false)
        }
        // The clipboard tab leaves voice results to the transcription tab.
        XCTAssertEqual(command(for: "1"), .quickPaste(1))
        XCTAssertEqual(command(for: "2"), .quickPaste(2))
        XCTAssertEqual(command(for: "9"), .quickPaste(9))
        XCTAssertNil(command(for: "1", flags: []))
        XCTAssertNil(command(for: "1", flags: [.command, .shift]))
        model.quickPaste(number: 1)
        model.quickPaste(number: 2)
        model.quickPaste(number: 9)
        XCTAssertEqual(pasted, ["text match"])
        model.category = .voice
        model.quickPaste(number: 1)
        XCTAssertEqual(pasted, ["text match", "voice match"])
        model.category = .snippet
        model.quickPaste(number: 1)
        XCTAssertEqual(pasted, ["text match", "voice match"])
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
        XCTAssertEqual(model.shortcutNumber(at: first), 1)
        XCTAssertNil(model.shortcutNumber(at: first - 1))

        model.quickPaste(number: 1)
        XCTAssertEqual(pasted, ["Row \(first + 1)"])

        // A new search starts numbering from the top again.
        model.query = "Row"
        XCTAssertEqual(model.firstVisibleIndex, 0)
    }
}
