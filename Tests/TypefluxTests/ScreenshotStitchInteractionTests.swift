import AppKit
import Testing
@testable import Typeflux

/// The stitch panel and the image editor driven with mouse events through their real windows: the controls are
/// found through accessibility, as a user's pointer would find them on screen.
@Suite("Screenshot stitch interaction", .serialized, .exclusiveUIState)
@MainActor
struct ScreenshotStitchInteractionTests {
    private typealias Support = SettingsBehaviorTestSupport

    /// SwiftUI publishes its accessibility nodes once something asks for them, as VoiceOver does.
    private func enableAccessibility() {
        _ = NSApplication.shared
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
    }

    private var screen: CGRect { NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900) }

    private func openStitch(count: Int = 3, entries: [ClipboardEntry] = []) async throws -> (ScreenshotStitchPanelController, ScreenshotStitchPanel) {
        enableAccessibility()
        let defaults = try #require(UserDefaults(suiteName: "StitchInteraction-\(UUID().uuidString)"))
        let controller = ScreenshotStitchPanelController(
            settingsStore: ScreenshotStitchSettingsStore(defaults: defaults), clipboardEntries: { [entries] in entries })
        let images = (0 ..< count).map { index in
            ScreenshotLoadedImage(image: ScreenCaptureTestSupport.image(width: 780, height: 1400,
                                                                        gray: 0.3 + CGFloat(index) * 0.2),
                                  scale: 2, url: nil, type: .png)
        }
        _ = controller.open(adding: images, on: screen) { _ in }
        await controller.model?.settle()
        await controller.picker.settle()
        let panel = try #require(controller.panel)
        panel.contentView?.layoutSubtreeIfNeeded()
        return (controller, panel)
    }

    private func element(_ identifier: String, in window: NSWindow) async throws -> Support.Element {
        var found: Support.Element?
        try await Support.wait("\(identifier) on screen") {
            // SwiftUI builds its accessibility nodes when they are asked for from the window.
            found = (Support.elements(in: window) + Support.elements(in: window.contentView as Any)).first {
                $0.value("accessibilityIdentifier") as? String == identifier && $0.frame.width > 0
            }
            return found != nil
        }
        return try #require(found)
    }

    /// A press, a few moves and a release from `start` by `offset`, in window points (y up), a frame apart as a
    /// hand would make them: SwiftUI reads a gesture across run loop turns.
    private func drag(in window: NSWindow, from start: NSPoint, by offset: CGVector) async throws {
        func send(_ type: NSEvent.EventType, _ point: NSPoint) async throws {
            NSApp.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1)))
            try await Task.sleep(for: .milliseconds(16))
        }
        try await send(.leftMouseDown, start)
        for step in 1 ... 8 where offset != .zero {
            let fraction = CGFloat(step) / 8
            try await send(.leftMouseDragged, NSPoint(x: start.x + offset.dx * fraction,
                                                      y: start.y + offset.dy * fraction))
        }
        try await send(.leftMouseUp, NSPoint(x: start.x + offset.dx, y: start.y + offset.dy))
    }

    private func click(in window: NSWindow, at point: NSPoint) async throws {
        try await drag(in: window, from: point, by: .zero)
    }

    /// The view as drawn, written out when `TYPEFLUX_SCREENSHOT_SNAPSHOTS` is set.
    private func snapshot(_ view: NSView, name: String) throws {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try ScreenshotSnapshotSupport.write(try #require(bitmap.cgImage), name: name)
    }

    private func center(of element: Support.Element, in window: NSWindow) -> NSPoint {
        window.convertPoint(fromScreen: NSPoint(x: element.frame.midX, y: element.frame.midY))
    }

    @Test func theHeaderSitsUnderTheTitleBarAndOnlyItMovesThePanel() async throws {
        let (controller, panel) = try await openStitch()
        defer { controller.close() }
        #expect(!panel.isMovableByWindowBackground)
        // The content fills the window from its top edge, so no see-through strip is left above the header.
        let undo = try await element("screenshot.stitch.undo", in: panel)
        #expect(panel.frame.maxY - undo.frame.midY < 36, "The header is level with the window buttons")
        let content = try #require(panel.contentView)
        #expect(content.frame.size == panel.frame.size)
        let visible = NSScreen.screens.first { $0.frame.intersects(panel.frame) }?.visibleFrame.size ?? .zero
        #expect(panel.frame.size == ScreenshotStitchView.size(for: visible), "No extra title bar height")
        #expect(content.acceptsFirstMouse(for: nil), "A press works while the panel is not key")
        func dragAreas(_ view: NSView) -> [AskWindowDragView] {
            (view as? AskWindowDragView).map { [$0] } ?? view.subviews.flatMap(dragAreas)
        }
        let header = try #require(dragAreas(content).first)
        let frame = header.convert(header.bounds, to: nil)
        #expect(frame.maxY >= panel.frame.height - 1, "The drag area is the header at the top")
        #expect(frame.height <= 48)
        for button in [NSWindow.ButtonType.closeButton, .zoomButton] {
            let button = try #require(panel.standardWindowButton(button))
            #expect(button.convert(button.bounds, to: nil).maxX <= ScreenshotStitchMetrics.titleInset - 10)
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            #expect(abs(panel.frame.height - center.y - ScreenshotStitchMetrics.headerHeight / 2) <= 1,
                    "The window buttons are level with the title")
        }
        try snapshot(content, name: "stitch-window")
        // The header's buttons take clicks where it runs under the title bar.
        let model = try #require(controller.model)
        model.update { $0.spacing = 3 }
        try await click(in: panel, at: center(of: undo, in: panel))
        #expect(model.settings.spacing != 3)
    }

    @Test func anArrowCanBeDrawnFromTheStitchToolbar() async throws {
        let (controller, panel) = try await openStitch(count: 2)
        defer { controller.close() }
        let model = try #require(controller.model)
        let arrow = try await element("screenshot.tool.arrow", in: panel)
        try await click(in: panel, at: center(of: arrow, in: panel))
        try await Support.wait("the inline editor is on screen") { model.markup.surface?.window === panel }
        let surface = try #require(model.markup.surface)
        let image = try #require(model.preview?.annotationGeometry.images.first)
        let visible = image.visible.intersection(surface.visibleRect)
        try #require(visible.width > 100 && visible.height > 100)
        let start = surface.convert(CGPoint(x: visible.midX - 40, y: visible.minY + 65), to: nil)
        try await drag(in: panel, from: start, by: CGVector(dx: 60, dy: -35))
        let mark = try #require(model.marks.first)
        #expect(mark.fragments.first?.owner == image.id)
        #expect(model.markup.editor.selected?.tool == .arrow)
        try snapshot(try #require(panel.contentView), name: "stitch-inline-window-arrow")

        try await key("e", code: 14, modifiers: .command, in: panel)
        #expect(!model.markup.isAnnotating && panel.isVisible)
        try await key("z", code: 6, modifiers: .command, in: panel)
        #expect(model.marks.isEmpty)
        try await key("z", code: 6, modifiers: [.command, .shift], in: panel)
        #expect(model.marks.first?.id == mark.id)
    }

    @Test func theSelectedImageIsRestoredAndTakenOutUnderTheCanvas() async throws {
        let (controller, panel) = try await openStitch()
        defer { controller.close() }
        let model = try #require(controller.model)
        let id = model.items[1].id
        model.setTrim(id, top: 120, bottom: 0)
        model.selection = id
        await model.settle()
        let info = try await element("screenshot.stitch.selection.info", in: panel)
        #expect(info.text.contains("120"))
        let restore = try await element("screenshot.stitch.selection.restore", in: panel)
        try await click(in: panel, at: center(of: restore, in: panel))
        #expect(model.items[1].trimTop == 0 && model.selection == id)
        // Esc lets go of the image before it leaves the window.
        try await key("\u{1b}", code: 53, in: panel)
        #expect(model.selection == nil && controller.isOpen)
        model.selection = id
        let remove = try await element("screenshot.stitch.selection.remove", in: panel)
        try await click(in: panel, at: center(of: remove, in: panel))
        #expect(model.items.count == 2 && model.selection == nil)
    }

    @Test func theOptionsOnTheRightChangeTheStitch() async throws {
        let (controller, panel) = try await openStitch()
        defer { controller.close() }
        let model = try #require(controller.model)
        for (identifier, isDone) in [
            ("arrangement.grid", { $0.arrangement == .grid }), ("columns.plus", { $0.columns == 3 }),
            ("columns.minus", { $0.columns == 2 }), ("uniform", { !$0.uniformSize }),
            ("mode.seamless", { $0.mode == .seamless })
        ] as [(String, (ScreenshotStitchSettings) -> Bool)] {
            let control = try await element("screenshot.stitch.\(identifier)", in: panel)
            try await click(in: panel, at: center(of: control, in: panel))
            #expect(isDone(model.settings), "\(identifier)")
        }
        let add = try await element("screenshot.stitch.add", in: panel)
        try await click(in: panel, at: center(of: add, in: panel))
        #expect(controller.picker.isActive && controller.picker.picked.count == 3)
        // The circle takes an image out without a double click.
        try await Support.wait("the list is on screen") { controller.picker.current != nil }
        let circle = try await element("screenshot.stitch.candidate.toggle", in: panel)
        try await click(in: panel, at: center(of: circle, in: panel))
        #expect(controller.picker.picked.count == 2)
    }

    @Test func draggingAnEdgeHandleCutsTheSelectedImage() async throws {
        let (controller, panel) = try await openStitch()
        defer { controller.close() }
        let model = try #require(controller.model)
        let id = model.items[0].id
        model.selection = id
        let origin = panel.frame.origin
        let bottom = try await element("screenshot.stitch.trimBottom", in: panel)
        // Up by 60 points cuts rows off the bottom.
        try await drag(in: panel, from: center(of: bottom, in: panel), by: CGVector(dx: 0, dy: 60))
        await model.settle()
        #expect(model.items[0].trimBottom > 0)
        #expect(model.items[0].trimTop == 0)
        #expect(panel.frame.origin == origin, "The drag trims; it does not move the panel")

        let top = try await element("screenshot.stitch.trimTop", in: panel)
        try await drag(in: panel, from: center(of: top, in: panel), by: CGVector(dx: 0, dy: -40))
        await model.settle()
        #expect(model.items[0].trimTop > 0)
        #expect(model.canUndo)
        try snapshot(try #require(panel.contentView), name: "stitch-window-trimmed")
    }

    @Test func draggingAnImageMovesItAndItsCornerResizesIt() async throws {
        let (controller, panel) = try await openStitch()
        defer { controller.close() }
        let model = try #require(controller.model)
        let id = model.items[0].id
        model.selection = id
        await model.settle()
        panel.contentView?.layoutSubtreeIfNeeded()
        let before = try #require(model.unreducedFrame(for: id))
        let origin = panel.frame.origin

        let resize = try await element("screenshot.stitch.resize", in: panel)
        // Up and left shrinks from the bottom-right corner, keeping the top-left anchored.
        try await drag(in: panel, from: center(of: resize, in: panel), by: CGVector(dx: -30, dy: 30))
        await model.settle()
        let resized = try #require(model.manualFrame(for: id))
        #expect(resized.width < before.width)
        #expect(resized.height < before.height)
        #expect(resized.origin == before.origin)
        #expect(model.items[0].trimTop == 0 && model.items[0].trimBottom == 0)

        let placement = try await element("screenshot.stitch.placement.0", in: panel)
        try await drag(in: panel, from: center(of: placement, in: panel), by: CGVector(dx: 20, dy: -10))
        await model.settle()
        let moved = try #require(model.manualFrame(for: id))
        #expect(moved.minX > resized.minX)
        #expect(moved.width == resized.width && moved.height == resized.height)
        #expect(panel.frame.origin == origin, "Dragging inside the preview never moves the panel")
    }

    @Test func clickingAnImageSelectsItInsteadOfTheLastOneAndTheBackgroundLetsItGo() async throws {
        let (controller, panel) = try await openStitch()
        defer { controller.close() }
        let model = try #require(controller.model)
        let ids = model.items.map(\.id)
        let first = try await element("screenshot.stitch.placement.0", in: panel)
        let second = try await element("screenshot.stitch.placement.1", in: panel)
        let last = try await element("screenshot.stitch.placement.2", in: panel)
        #expect(second.frame.maxY < first.frame.minY, "The images are stacked with a gap between them")
        try await click(in: panel, at: center(of: first, in: panel))
        #expect(model.selection == ids[0], "A click selects the image under the pointer, not the last drawn one")
        try await click(in: panel, at: center(of: second, in: panel))
        #expect(model.selection == ids[1])
        try await click(in: panel, at: center(of: last, in: panel))
        #expect(model.selection == ids[2])
        try await click(in: panel, at: center(of: last, in: panel))
        #expect(model.selection == nil, "A second click on the selected image lets it go")
        try await click(in: panel, at: center(of: first, in: panel))
        #expect(model.selection == ids[0])
        // Away from the centered trim handle, which reaches below the selected image into the gap.
        let gap = NSPoint(x: first.frame.minX + 8, y: (first.frame.minY + second.frame.maxY) / 2)
        try await click(in: panel, at: panel.convertPoint(fromScreen: gap))
        #expect(model.selection == nil, "A click on the canvas behind the images clears the selection")
    }

    @Test func anImageClickedMovesResizesAndMovesAgain() async throws {
        let (controller, panel) = try await openStitch()
        defer { controller.close() }
        let model = try #require(controller.model)
        let id = model.items[0].id
        try await click(in: panel, at: center(of: try await element("screenshot.stitch.placement.0", in: panel), in: panel))
        #expect(model.selection == id)
        await model.settle()
        panel.contentView?.layoutSubtreeIfNeeded()
        let before = try #require(model.unreducedFrame(for: id))

        try await drag(in: panel, from: center(of: try await element("screenshot.stitch.placement.0", in: panel), in: panel),
                       by: CGVector(dx: 15, dy: 10))
        await model.settle()
        let once = try #require(model.manualFrame(for: id))
        #expect(once.minX > before.minX && once.minY < before.minY)
        #expect(once.width == before.width && once.height == before.height)

        try await Task.sleep(for: .milliseconds(120))
        try await drag(in: panel, from: center(of: try await element("screenshot.stitch.placement.0", in: panel), in: panel),
                       by: CGVector(dx: 12, dy: 8))
        await model.settle()
        let twice = try #require(model.manualFrame(for: id))
        #expect(twice.minX > once.minX && twice.minY < once.minY, "The image drags again after its first drag")
        #expect(twice.width == once.width && twice.height == once.height)

        try await Task.sleep(for: .milliseconds(120))
        let resize = try await element("screenshot.stitch.resize", in: panel)
        try await drag(in: panel, from: center(of: resize, in: panel), by: CGVector(dx: -30, dy: 30))
        await model.settle()
        let resized = try #require(model.manualFrame(for: id))
        #expect(resized.width < twice.width && resized.height < twice.height)
        #expect(resized.origin == twice.origin)

        try await Task.sleep(for: .milliseconds(120))
        try await drag(in: panel, from: center(of: try await element("screenshot.stitch.placement.0", in: panel), in: panel),
                       by: CGVector(dx: -12, dy: -10))
        await model.settle()
        let again = try #require(model.manualFrame(for: id))
        #expect(again.minX < resized.minX && again.minY > resized.minY, "The image drags after its corner resizes it")
        #expect(again.width == resized.width && again.height == resized.height)
    }

    @Test func draggingAThumbnailReordersTheImages() async throws {
        let (controller, panel) = try await openStitch()
        defer { controller.close() }
        let model = try #require(controller.model)
        let ids = model.items.map(\.id)
        let origin = panel.frame.origin
        let second = try await element("screenshot.stitch.item.1", in: panel)
        try await click(in: panel, at: center(of: second, in: panel))
        #expect(model.selection == ids[1], "The first click selects, even while the panel is not key")
        let first = try await element("screenshot.stitch.item.0", in: panel)
        let pitch = second.frame.midY - first.frame.midY
        try await drag(in: panel, from: center(of: first, in: panel), by: CGVector(dx: 0, dy: pitch * 2.2))
        #expect(model.items.map(\.id) == [ids[1], ids[2], ids[0]])
        #expect(panel.frame.origin == origin, "The drag reorders; it does not move the panel")
    }

    private func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [],
                     in window: NSWindow) async throws {
        NSApp.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        try await Task.sleep(for: .milliseconds(60))
    }

    @Test func draggingTheCanvasResizesItAndKeepsTheImagesInPlace() async throws {
        let (controller, panel) = try await openStitch()
        defer { controller.close() }
        let model = try #require(controller.model)
        #expect(!(panel.firstResponder is NSText), "No size field takes the keys when the window opens")
        let before = model.canvasRect, frames = model.items.map { model.unreducedFrame(for: $0.id) }
        let right = try await element("screenshot.stitch.canvas.handle.1.0", in: panel)
        try await drag(in: panel, from: center(of: right, in: panel), by: CGVector(dx: 60, dy: 0))
        await model.settle()
        let wider = model.canvasRect
        #expect(wider.width > before.width && wider.height == before.height)
        #expect(wider.minX == before.minX, "The left edge stays")
        #expect(model.items.map { model.unreducedFrame(for: $0.id) } == frames)
        #expect(!model.isAdjustingCanvas && model.preview?.isAdjusting == false)

        // The view draws the wider canvas centered again before the next drag starts.
        try await Task.sleep(for: .milliseconds(200))
        panel.contentView?.layoutSubtreeIfNeeded()
        let corner = try await element("screenshot.stitch.canvas.handle.1.1", in: panel)
        try await drag(in: panel, from: center(of: corner, in: panel), by: CGVector(dx: -100, dy: 120))
        await model.settle()
        #expect(model.canvasRect.width < before.width && model.canvasRect.height < before.height)
        #expect(model.preview?.cutsImages == true)
        _ = try await element("screenshot.stitch.canvas.cut", in: panel)
        try snapshot(try #require(panel.contentView), name: "stitch-window-canvas-cut")
        let auto = try await element("screenshot.stitch.canvas.auto", in: panel)
        try await click(in: panel, at: center(of: auto, in: panel))
        #expect(model.canvasRect == before)
    }

    @Test func aCanvasSizeIsTyped() async throws {
        let (controller, panel) = try await openStitch(count: 1)
        defer { controller.close() }
        let model = try #require(controller.model)
        let field = try await element("screenshot.stitch.canvas.width", in: panel)
        try await click(in: panel, at: center(of: field, in: panel))
        try await Support.wait("the field has the keys") { panel.firstResponder is NSText }
        (panel.firstResponder as? NSText)?.selectAll(nil)
        for (character, code) in [("2", 19), ("0", 29), ("0", 29), ("0", 29)] as [(String, UInt16)] {
            try await key(character, code: code, in: panel)
        }
        #expect(model.canvasDraft.width == "2000")
        try await key("\r", code: 36, in: panel)
        #expect(model.canvas?.size.width == 2000)
        #expect(controller.isVisible && controller.isOpen, "Return applies the size; it does not copy")
        await model.settle()
    }

    /// The rows read `NSApp.currentEvent`, which synthetic events do not set, so each one is handed its event.
    private func clickFirstRow(in window: NSWindow, clicks: Int) throws {
        func controls(_ view: NSView) -> [ClipboardRowClickArea.Control] {
            (view as? ClipboardRowClickArea.Control).map { [$0] } ?? view.subviews.flatMap(controls)
        }
        let rows = controls(try #require(window.contentView))
        let row = try #require(rows.max { $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY })
        let frame = row.convert(row.bounds, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: frame.midX, y: frame.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: clicks, pressure: 1))
            for row in rows { row.currentEvent = { event } }
            window.sendEvent(event)
        }
    }

    @Test func imagesArePickedWithTheMouseAndTheKeyboard() async throws {
        let folder = ScreenshotStitchPickerTests.Folder()
        let urls = try (0 ..< 3).map { try folder.image("\($0).png", width: 300, height: 200) }
        let entries = urls.enumerated().map { index, url in
            ScreenshotStitchPickerTests.entry(url, minutesAgo: 0, size: CGSize(width: 300, height: 200),
                                              now: Date().addingTimeInterval(-Double(index)))
        }
        let (controller, panel) = try await openStitch(count: 0, entries: entries)
        defer { controller.close() }
        let picker = controller.picker, ids = picker.candidates.map(\.id)
        #expect(ids.count == 3)
        try await key(" ", code: 49, in: panel)
        #expect(picker.isQuickLooking)
        _ = try await element("screenshot.stitch.quickLook.close", in: panel)
        try await key("\u{1b}", code: 53, in: panel)
        #expect(!picker.isQuickLooking && picker.isActive)
        try await key("\u{F701}", code: 125, modifiers: [.function, .numericPad], in: panel)
        #expect(picker.highlighted == ids[1])
        try await key("\r", code: 36, in: panel)
        #expect(picker.picked == [ids[1]])

        try clickFirstRow(in: panel, clicks: 1)
        #expect(picker.highlighted == ids[0] && picker.picked.count == 1, "A click only shows the image")
        try clickFirstRow(in: panel, clicks: 2)
        #expect(picker.picked == [ids[1], ids[0]], "A double click picks it")
        try await key("j", code: 38, modifiers: .command, in: panel)
        await controller.model?.settle()
        #expect(!picker.isActive)
        #expect(controller.model?.items.map(\.url) == [urls[1], urls[0]])
    }

    @Test func theMoreMenuOfAnOpenedImageShowsOnTheDisplay() async throws {
        _ = NSApplication.shared
        let editor = ScreenshotLongImageEditorController()
        var options = ScreenshotLongImageOptions()
        options.title = "demo.png"
        options.allowsCrop = true
        options.savesCopy = true
        options.canReplaceOriginal = true
        options.canAddToStitch = true
        let display = ScreenSnapshot.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 2400), scale: 2,
                                             image: ScreenCaptureTestSupport.image(width: 2400, height: 4800))
        editor.present(display, on: screen, options: options) { _ in }
        defer { editor.dismiss() }
        let panel = try #require(editor.panel)
        let view = try #require(editor.editorView)
        let more = try await element("screenshot.more", in: panel)
        try await click(in: panel, at: center(of: more, in: panel))
        #expect(view.canvas.toolbarState.showsMoreMenu)
        let replace = try await element("screenshot.more.replaceOriginal", in: panel)
        let addToStitch = try await element("screenshot.more.addToStitch", in: panel)
        for row in [replace, addToStitch] {
            #expect(panel.frame.contains(row.frame), "\(row.label) is on the display")
        }
        try snapshot(view, name: "editor-more-menu")
        try await click(in: panel, at: center(of: more, in: panel))
        #expect(!view.canvas.toolbarState.showsMoreMenu)
    }
}
