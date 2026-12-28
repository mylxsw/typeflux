import AppKit
@testable import Typeflux
import SwiftUI
import XCTest

/// Renders the shelf with every entry kind and state, and drives the controller in shelf style.
/// Snapshots are written when `TYPEFLUX_CLIPBOARD_SNAPSHOT_DIR` is set.
final class ClipboardShelfPresentationTests: XCTestCase {
    private var directory: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private var settings: SettingsStore!
    private var controller: ClipboardPanelController!

    override func setUp() {
        super.setUp()
        directory = ClipboardTestSupport.temporaryDirectory("ClipboardShelfPresentationTests")
        suite = "ClipboardShelfPresentationTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        settings = SettingsStore(defaults: defaults)
        settings.clipboardPanelStyle = .shelf
        controller = ClipboardPanelController(settingsStore: settings)
        controller.reduceMotion = { true }
    }

    override func tearDown() {
        controller.dismiss()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func entries() -> [ClipboardEntry] {
        var snippet = ClipboardTestSupport.entry(.text, text: "Best regards,\nTypeflux")
        snippet.snippet = ClipboardSnippet(name: "Signature", alias: "sign")
        return [snippet] + ClipboardTestSupport.allKindsEntries(in: directory)
    }

    @MainActor
    func testShelfCardsForwardClicksInEachState() {
        var entries = entries()
        entries.append(ClipboardTestSupport.entry(.files, filePaths: (1 ... 6).map { "/tmp/file\($0).txt" }))
        entries.append(ClipboardTestSupport.entry(.document, filePaths: ["/tmp/plan.docx"]))
        let states: [(selected: Bool, hovered: Bool, missing: Bool, number: Int?)] = [
            (false, false, false, nil), (true, false, false, 1), (false, true, true, 9), (false, false, false, 10)
        ]
        for (index, entry) in entries.enumerated() {
            for state in states {
                var clicks: [Int] = []
                let card = ClipboardShelfCard(
                    entry: entry, index: index, isSelected: state.selected, isHovered: state.hovered,
                    isMissing: state.missing, number: state.number, onClick: { clicks.append($0) }
                )
                card.onClick(2)
                card.onPerform(.paste)
                card.onHover(true)
                XCTAssertEqual(clicks, [2])
            }
        }
    }

    // MARK: - Controller

    @MainActor
    private func press(
        _ keyCode: UInt16, _ characters: String = "", flags: NSEvent.ModifierFlags = [], repeat isRepeat: Bool = false
    ) throws -> Bool {
        let panel = try XCTUnwrap(controller.presentedWindow)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: keyCode
        ))
        return controller.handleKeyDown(event)
    }

    private func textModel(count: Int = 4) -> ClipboardPanelModel {
        let model = ClipboardPanelModel()
        model.reset(entries: (0 ..< count).map {
            ClipboardTestSupport.entry(.text, text: "item \($0)", sourceBundleID: "com.apple.Notes", sourceAppName: "Notes")
        })
        return model
    }

    private func drainMainQueue() {
        let done = expectation(description: "main queue")
        DispatchQueue.main.async { DispatchQueue.main.async { done.fulfill() } }
        wait(for: [done], timeout: 2)
    }

    @MainActor
    func testShelfOpensAlongTheBottomOfTheScreenAndArrowsMoveTheSelection() throws {
        let model = textModel()
        controller.present(model)
        XCTAssertEqual(controller.style, .shelf)
        let panel = try XCTUnwrap(controller.presentedWindow)
        let screen = try XCTUnwrap((panel.screen ?? NSScreen.main)?.visibleFrame)
        XCTAssertEqual(panel.frame, ClipboardPanelPlacement.shelfFrame(height: ClipboardShelfView.height, screen: screen))
        XCTAssertEqual(panel.alphaValue, 1, "Reduced motion shows the shelf at once")

        XCTAssertTrue(try press(124))
        XCTAssertTrue(try press(124))
        XCTAssertEqual(model.selectedIndex, 2)
        XCTAssertTrue(try press(123))
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertTrue(try press(124, flags: .command))
        XCTAssertEqual(model.selectedIndex, 3)
        XCTAssertTrue(try press(123, flags: .command))
        XCTAssertEqual(model.selectedIndex, 0)
        XCTAssertFalse(try press(0, "a"), "Typing goes to the search field")
    }

    @MainActor
    func testPrewarmedShelfStaysHiddenUntilPresented() throws {
        let model = textModel()
        controller.prewarm(model)
        XCTAssertNil(controller.presentedWindow)
        XCTAssertEqual(controller.hostedRootBuildCount, 1)

        controller.present(model)
        let panel = try XCTUnwrap(controller.presentedWindow)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(controller.style, .shelf)
        XCTAssertEqual(controller.hostedRootBuildCount, 1, "Presenting must reuse the prewarmed SwiftUI tree")

        controller.dismiss()
        controller.present(model)
        XCTAssertEqual(controller.hostedRootBuildCount, 1, "Reopening must not rebuild all rows")
    }

    @MainActor
    func testSpaceAndVerticalArrowsShowThePreviewWindowAboveTheShelf() throws {
        let model = textModel()
        model.showsPreview = false
        controller.present(model)
        XCTAssertTrue(try press(49, " "))
        XCTAssertTrue(model.showsPreview)
        drainMainQueue()
        let preview = try XCTUnwrap(controller.presentedPreviewWindow)
        let panel = try XCTUnwrap(controller.presentedWindow)
        XCTAssertEqual(preview.frame.minY, panel.frame.maxY + ClipboardPanelPlacement.shelfMargin)
        XCTAssertEqual(preview.frame.size, ClipboardShelfPreview.size)
        XCTAssertTrue(panel.childWindows?.contains(preview) == true)
        XCTAssertFalse(preview.canBecomeKey)

        let shelfHeight = panel.frame.height
        model.perform(.editBeforePaste, at: 0)
        drainMainQueue()
        XCTAssertNil(controller.presentedPreviewWindow, "Editing covers the shelf; the preview steps aside")
        XCTAssertEqual(panel.frame.height, ClipboardShelfView.editingHeight, "The shelf grows to fit the editor")
        XCTAssertEqual(panel.frame.minY, ClipboardPanelPlacement.shelfFrame(height: 1, screen: try XCTUnwrap(
            (panel.screen ?? NSScreen.main)?.visibleFrame)).minY, "It grows upward from the same bottom edge")
        model.cancelEdit()
        drainMainQueue()
        XCTAssertEqual(panel.frame.height, shelfHeight)
        XCTAssertNotNil(controller.presentedPreviewWindow)
        model.perform(.saveSnippet, at: 0)
        drainMainQueue()
        XCTAssertEqual(panel.frame.height, ClipboardShelfView.editingHeight)
        model.cancelSnippetEdit()
        drainMainQueue()
        XCTAssertEqual(panel.frame.height, shelfHeight)

        XCTAssertTrue(try press(125))
        drainMainQueue()
        XCTAssertNil(controller.presentedPreviewWindow)
        XCTAssertTrue(try press(126))
        drainMainQueue()
        XCTAssertNotNil(controller.presentedPreviewWindow)

        controller.dismiss()
        XCTAssertNil(controller.presentedPreviewWindow, "Dismissing closes the preview too")
    }

    @MainActor
    func testConfirmationHoldsTheShelfArrows() throws {
        let model = textModel()
        controller.present(model)
        model.requestClearUnpinned()
        XCTAssertTrue(try press(124))
        XCTAssertTrue(try press(123))
        XCTAssertEqual(model.selectedIndex, 0)
        XCTAssertTrue(try press(53))
        controller.dismiss()
        settings.clipboardPanelStyle = .list
        controller.present(model)
        model.requestClearUnpinned()
        XCTAssertFalse(try press(123), "The list leaves horizontal arrows to the search field")
        XCTAssertNotNil(model.pendingConfirmation)
    }

    @MainActor
    func testMouseWheelMovesTheSelectionOnlyOverTheShelf() throws {
        let model = textModel()
        controller.present(model)
        XCTAssertTrue(controller.handleShelfScroll(deltaX: 0, deltaY: -1, isPrecise: false))
        XCTAssertTrue(controller.handleShelfScroll(deltaX: 0, deltaY: -1, isPrecise: false))
        XCTAssertTrue(controller.handleShelfScroll(deltaX: 0, deltaY: 1, isPrecise: false))
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertFalse(controller.handleShelfScroll(deltaX: 0, deltaY: -1, isPrecise: true), "Trackpads scroll the rail")
        model.requestClearUnpinned()
        XCTAssertFalse(controller.handleShelfScroll(deltaX: 0, deltaY: -1, isPrecise: false))
        XCTAssertEqual(model.selectedIndex, 1)
        model.cancelPending()

        // Synthesized wheel events have no window, so they are never the shelf's.
        let cgEvent = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                            wheel1: -1, wheel2: 0, wheel3: 0))
        XCTAssertFalse(controller.handleScrollWheel(try XCTUnwrap(NSEvent(cgEvent: cgEvent))))

        controller.dismiss()
        XCTAssertFalse(controller.handleShelfScroll(deltaX: 0, deltaY: -1, isPrecise: false))
    }

    @MainActor
    func testSwitchingBackToTheListRestoresItsFrameAndKeys() throws {
        let model = textModel()
        controller.present(model)
        controller.dismiss()
        settings.clipboardPanelStyle = .list
        model.showsPreview = false
        controller.present(model)
        XCTAssertEqual(controller.style, .list)
        let panel = try XCTUnwrap(controller.presentedWindow)
        XCTAssertEqual(panel.frame.size, ClipboardPanelView.size(showsPreview: false))
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertTrue(try press(125))
        XCTAssertEqual(model.selectedIndex, 1, "The list moves with the vertical arrows")
        XCTAssertFalse(try press(49, " "), "Space is typed into the list's search")
    }

    @MainActor
    func testMenuStyleChangeKeepsTheCurrentSearchAndSelection() throws {
        let model = textModel()
        controller.present(model)
        model.query = "item"
        model.select(index: 2)
        let selectedID = model.selectedEntry?.id

        model.onPanelStyleChange?(.list)
        XCTAssertEqual(settings.clipboardPanelStyle, .list)
        XCTAssertEqual(controller.style, .list)
        XCTAssertEqual(controller.presentedWindow?.frame.size, ClipboardPanelView.size(showsPreview: false))
        XCTAssertEqual(model.query, "item")
        XCTAssertEqual(model.selectedEntry?.id, selectedID)

        model.onPanelStyleChange?(.shelf)
        XCTAssertEqual(settings.clipboardPanelStyle, .shelf)
        XCTAssertEqual(controller.style, .shelf)
        XCTAssertEqual(model.query, "item")
        XCTAssertEqual(model.selectedEntry?.id, selectedID)
        XCTAssertNotNil(controller.presentedWindow)
    }

}
