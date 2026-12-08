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

    func testPanelRendersMissingFilesSelectedAndCollapsed() {
        let model = ClipboardPanelModel()
        model.fileExists = { _ in false }
        model.reset(entries: allKindsEntries())
        for index in model.visibleEntries.indices {
            model.select(index: index)
            let host = NSHostingView(rootView: ClipboardPanelView(model: model, focusRequest: index))
            host.frame = NSRect(x: 0, y: 0, width: ClipboardPanelView.width, height: ClipboardPanelView.height)
            host.layoutSubtreeIfNeeded()
            XCTAssertNotNil(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        }
    }

    /// The toolbar, pause chip, app filter, editor and confirmation draw; snapshots are written
    /// when `TYPEFLUX_CLIPBOARD_SNAPSHOT_DIR` is set.
    @MainActor
    func testPanelStatesDraw() throws {
        let output = ProcessInfo.processInfo.environment["TYPEFLUX_CLIPBOARD_SNAPSHOT_DIR"]
        let entries = [
            ClipboardTestSupport.entry(.text, text: "Pinned note", sourceBundleID: "com.apple.Notes",
                                       sourceAppName: "Notes", isPinned: true),
            ClipboardTestSupport.entry(.text, text: "https://example.com/very/long/path", sourceBundleID: "com.apple.Safari",
                                       sourceAppName: "Safari"),
            ClipboardTestSupport.entry(.text, text: "Meeting at 10", sourceBundleID: "com.apple.Safari",
                                       sourceAppName: "Safari")
        ]
        let states: [(String, (ClipboardPanelModel) -> Void)] = [
            ("paused", { $0.isRecordingPaused = true }),
            ("filtered", { $0.setAppFilter(ClipboardAppFilter(bundleID: "com.apple.Safari", name: "Safari")) }),
            ("editing", { $0.perform(.editBeforePaste, at: 2) }),
            ("confirm", { $0.requestClearUnpinned() })
        ]
        for (name, configure) in states {
            let model = ClipboardPanelModel()
            model.reset(entries: entries)
            configure(model)
            let host = NSHostingView(rootView: ClipboardPanelView(model: model, focusRequest: 0))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = NSRect(x: 0, y: 0, width: ClipboardPanelView.width, height: ClipboardPanelView.height)
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let output else { continue }
            let canvas = NSImage(size: host.bounds.size)
            canvas.lockFocus()
            NSColor(white: 0.13, alpha: 1).setFill()
            NSBezierPath(roundedRect: host.bounds, xRadius: 16, yRadius: 16).fill()
            rep.draw(in: host.bounds)
            canvas.unlockFocus()
            let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(canvas.tiffRepresentation))?
                .representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("clipboard-state-\(name).png"))
        }
    }

    func testThumbnailWidthFollowsTheImageShape() {
        XCTAssertEqual(ClipboardInlineMedia.thumbnailWidth(for: nil), 96)
        XCTAssertEqual(ClipboardInlineMedia.thumbnailWidth(for: CGSize(width: 0, height: 10)), 96)
        XCTAssertEqual(ClipboardInlineMedia.thumbnailWidth(for: CGSize(width: 1280, height: 640)), 128)
        XCTAssertEqual(ClipboardInlineMedia.thumbnailWidth(for: CGSize(width: 4000, height: 500)), 220)
        XCTAssertEqual(ClipboardInlineMedia.thumbnailWidth(for: CGSize(width: 500, height: 4000)), 48)
    }

    func testPanelRendersEveryKindSelected() {
        let model = ClipboardPanelModel()
        model.reset(entries: allKindsEntries())
        for index in model.visibleEntries.indices {
            model.select(index: index)
            let host = NSHostingView(rootView: ClipboardPanelView(model: model, focusRequest: index))
            host.frame = NSRect(x: 0, y: 0, width: ClipboardPanelView.width, height: ClipboardPanelView.height)
            host.layoutSubtreeIfNeeded()
            XCTAssertNotNil(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        }
        model.query = "nothing matches"
        model.showNotice("notice")
        let host = NSHostingView(rootView: ClipboardPanelView(model: model, focusRequest: 0))
        host.frame = NSRect(x: 0, y: 0, width: ClipboardPanelView.width, height: ClipboardPanelView.height)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(model.visibleEntries.isEmpty)
    }

    /// Writes PNG snapshots for review when `TYPEFLUX_CLIPBOARD_SNAPSHOT_DIR` is set.
    @MainActor
    func testWritesReviewSnapshotsWhenRequested() async throws {
        guard let output = ProcessInfo.processInfo.environment["TYPEFLUX_CLIPBOARD_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set TYPEFLUX_CLIPBOARD_SNAPSHOT_DIR to write snapshots")
        }
        let model = ClipboardPanelModel()
        var entries = allKindsEntries()
        entries[1] = ClipboardTestSupport.entry(
            .text, date: Date().addingTimeInterval(-120),
            text: "可以开始开发了。需要注意的是，官方模型只是作为一种方便用户接入和配置的方式。", sourceAppName: "Linear"
        )
        for (name, appearance, selection) in [
            ("dark-text", NSAppearance.Name.darkAqua, 1), ("light-image", .aqua, 4), ("dark-image", .darkAqua, 4),
            ("dark-images", .darkAqua, 5), ("dark-pdf", .darkAqua, 6), ("dark-video", .darkAqua, 7),
            ("dark-audio", .darkAqua, 8), ("dark-files", .darkAqua, 10)
        ] {
            // Rotate the selected row to the top so it is in view without scrolling.
            model.reset(entries: Array(entries[selection...] + entries[..<selection]))
            let host = NSHostingView(rootView: ClipboardPanelView(model: model, focusRequest: 0))
            host.appearance = NSAppearance(named: appearance)
            host.frame = NSRect(x: 0, y: 0, width: ClipboardPanelView.width, height: ClipboardPanelView.height)
            host.layoutSubtreeIfNeeded()
            // Let thumbnails load.
            try await Task.sleep(for: .milliseconds(600))
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let canvas = NSImage(size: host.bounds.size)
            canvas.lockFocus()
            (appearance == .aqua ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.13, alpha: 1)).setFill()
            NSBezierPath(roundedRect: host.bounds, xRadius: 16, yRadius: 16).fill()
            rep.draw(in: host.bounds)
            canvas.unlockFocus()
            let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(canvas.tiffRepresentation))?
                .representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("clipboard-\(name).png"))
        }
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
        for category: ClipboardCategory in [.snippet, .voice, .screenshot, .uploaded, .all] {
            XCTAssertTrue(key(48, "\t"))
            XCTAssertEqual(model.category, category)
        }
        for category: ClipboardCategory in [.uploaded, .screenshot, .voice, .snippet, .all] {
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
