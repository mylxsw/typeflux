import AppKit
import SwiftUI
import XCTest
@testable import Typeflux

final class ClipboardPanelNumberShortcutTests: XCTestCase {
    @MainActor
    private func window() throws -> NSWindow {
        try XCTUnwrap(ClipboardTestSupport.presentedPanel())
    }

    @MainActor
    func testControllerPastesTheNumberedSearchResultOnce() throws {
        let suite = "ClipboardNumbers.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = ClipboardPanelController(settingsStore: SettingsStore(defaults: defaults))
        defer { controller.dismiss() }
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
        controller.present(model)
        let panel = try window()
        model.query = "match"
        @MainActor func press(_ number: String, flags: NSEvent.ModifierFlags = .command, repeatKey: Bool = false) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: number,
                charactersIgnoringModifiers: number, isARepeat: repeatKey, keyCode: 19
            ))
            return controller.handleKeyDown(event)
        }
        // The clipboard tab leaves voice results to the transcription tab.
        XCTAssertTrue(try press("1"))
        XCTAssertEqual(pasted, ["text match"])
        XCTAssertTrue(try press("1", repeatKey: true))
        XCTAssertTrue(try press("2"), "A number past the visible rows is consumed but pastes nothing")
        XCTAssertTrue(try press("9"))
        XCTAssertFalse(try press("1", flags: []))
        XCTAssertFalse(try press("1", flags: [.command, .shift]))
        XCTAssertEqual(pasted, ["text match"])
        model.category = .voice
        XCTAssertTrue(try press("1"))
        XCTAssertEqual(pasted, ["text match", "voice match"])
        model.category = .snippet
        XCTAssertTrue(try press("1"))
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
