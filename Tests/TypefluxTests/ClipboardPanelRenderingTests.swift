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

    /// A panel dismissed by another controller keeps the clipboard identifier in `NSApp.windows`;
    /// tests must drive the panel their own controller presented.
    func testPresentedPanelIgnoresPanelsDismissedByOtherControllers() throws {
        let suite = "ClipboardPanelRenderingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ClipboardPanelModel()
        model.reset(entries: Array(allKindsEntries().dropFirst().prefix(2)))

        let earlier = ClipboardPanelController(settingsStore: SettingsStore(defaults: defaults))
        let stale = try ClipboardTestSupport.withPresentedPanel(earlier, model) { $0 }
        XCTAssertFalse(earlier.isPresented)
        XCTAssertNil(ClipboardTestSupport.presentedPanel())
        XCTAssertTrue(NSApplication.shared.windows.contains { $0 === stale })

        let controller = ClipboardPanelController(settingsStore: SettingsStore(defaults: defaults))
        controller.present(model)
        defer { controller.dismiss() }
        let current = try XCTUnwrap(ClipboardTestSupport.presentedPanel())
        XCTAssertFalse(current === stale)
        XCTAssertTrue(controller.handleKeyDown(try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: current.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125
        ))))
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertFalse(controller.handleKeyDown(try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: stale.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125
        ))), "Keys sent to the stale panel do not reach the presented one")
    }

    /// A test that fails right after presenting still dismisses, so its panel cannot become the
    /// stale one the next test finds.
    func testPresentedPanelIsDismissedWhenTheTestFailsEarly() throws {
        let suite = "ClipboardPanelRenderingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ClipboardPanelModel()
        model.reset(entries: Array(allKindsEntries().prefix(2)))
        let controller = ClipboardPanelController(settingsStore: SettingsStore(defaults: defaults))
        struct EarlyFailure: Error {}

        var presentedDuringBody = false
        XCTAssertThrowsError(try ClipboardTestSupport.withPresentedPanel(controller, model) { _ in
            presentedDuringBody = controller.isPresented
            throw EarlyFailure()
        }) { XCTAssertTrue($0 is EarlyFailure) }
        XCTAssertTrue(presentedDuringBody)
        XCTAssertFalse(controller.isPresented)
        XCTAssertNil(ClipboardTestSupport.presentedPanel())
    }

    func testControllerPresentsHandlesKeysAndDismisses() throws {
        let suite = "ClipboardPanelRenderingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let controller = ClipboardPanelController(settingsStore: settings)
        let model = ClipboardPanelModel()
        var actions: [ClipboardEntryAction] = []
        var dismissed = 0
        model.onAction = { action, _ in actions.append(action) }
        model.onDismiss = { dismissed += 1 }
        model.reset(entries: Array(allKindsEntries().prefix(4)))

        XCTAssertFalse(controller.isPresented)
        controller.present(model)
        // Dismissing twice is harmless; an early failure must not leave the panel visible.
        defer { controller.dismiss() }
        XCTAssertTrue(controller.isPresented)

        let window = try XCTUnwrap(ClipboardTestSupport.presentedPanel())
        let screen = try XCTUnwrap(window.screen)
        // The card's top edge at `top`, centred and kept inside the usable area. On a display
        // shorter than the panel AppKit then holds it below the menu bar, so compare with the
        // frame the window server allows rather than assume the host display fits 560pt.
        func placed(top: CGFloat) -> NSRect {
            let visible = screen.visibleFrame
            let wanted = NSRect(x: (visible.midX - 256).rounded(), y: top - 560, width: 512, height: 560)
            return window.constrainFrameRect(AskLauncherPlacement.clamped(wanted, screen: visible), to: screen)
        }
        XCTAssertEqual(window.frame,
                       placed(top: AskLauncherPlacement.top(on: screen.visibleFrame) - AskMetrics.launcherGutter))
        XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 0.5)
        XCTAssertEqual(window.frame.size, NSSize(width: 512, height: 560))

        // Reopening follows the launcher's saved vertical position on this display.
        settings.askLauncherPosition = .lastPosition
        settings.askLauncherAnchors = [
            AskLauncherPlacement.key(for: screen): .init(left: 100, fromTop: 90)
        ]
        controller.dismiss()
        controller.present(model)
        XCTAssertEqual(window.frame, placed(top: screen.visibleFrame.maxY - 90 - AskMetrics.launcherGutter))
        XCTAssertEqual(window.frame.midX, screen.visibleFrame.midX, accuracy: 0.5)

        settings.askLauncherPosition = .center
        controller.dismiss()
        controller.present(model)
        XCTAssertEqual(window.frame,
                       placed(top: AskLauncherPlacement.top(on: screen.visibleFrame) - AskMetrics.launcherGutter))
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> Bool {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            )!
            return controller.handleKeyDown(event)
        }

        XCTAssertTrue(key(125, ""))
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertTrue(key(126, ""))
        XCTAssertEqual(model.selectedIndex, 0)
        for category: ClipboardCategory in [.snippet, .voice, .screenshot, .all] {
            XCTAssertTrue(key(48, "\t"))
            XCTAssertEqual(model.category, category)
        }
        for category: ClipboardCategory in [.screenshot, .voice, .snippet, .all] {
            XCTAssertTrue(key(48, "\t", .shift))
            XCTAssertEqual(model.category, category)
        }
        XCTAssertTrue(key(35, "p", .command))
        XCTAssertTrue(key(19, "2", .command))
        XCTAssertTrue(key(36, "\r"))
        XCTAssertFalse(key(0, "a"))
        XCTAssertEqual(actions, [.togglePin, .paste, .paste])
        XCTAssertTrue(key(53, "\u{1b}"))
        XCTAssertEqual(dismissed, 1)

        controller.toggleQuickLook(urls: [])
        controller.dismiss()
        XCTAssertFalse(controller.isPresented)
        XCTAssertFalse(key(125, ""))
    }
}
