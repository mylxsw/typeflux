import AppKit
import ImageIO
import QuartzCore
import ScreenCaptureKit
@testable import Typeflux
import XCTest

/// Opt-in window-level evidence for the annotation workflow, using only our own test windows.
@MainActor
final class ScreenshotEditingAcceptanceTests: XCTestCase {
    private typealias Key = ScreenshotOverlayView.Key
    private let screen = CGRect(x: 0, y: 0, width: 1100, height: 700)

    private func directory() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment[ScreenshotSnapshotSupport.environmentKey] else {
            throw XCTSkip("Set TYPEFLUX_SCREENSHOT_SNAPSHOTS to collect editor acceptance evidence")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @available(macOS 14.4, *)
    private func capture(_ panel: NSWindow) async throws -> CGImage {
        panel.displayIfNeeded()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(120))
        let content = try await SCShareableContent.currentProcess
        let window = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(panel.frame.width * scale)
        configuration.height = Int(panel.frame.height * scale)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                          configuration: configuration)
    }

    private func send(_ key: UInt16, _ text: String, _ modifiers: NSEvent.ModifierFlags = [], to panel: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: key))
        NSApp.sendEvent(event)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, in view: NSView) throws {
        let window = try XCTUnwrap(view.window)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        window.sendEvent(event)
    }

    private func drag(_ start: CGPoint, to end: CGPoint, in view: NSView) throws {
        try mouse(.leftMouseDown, start, in: view)
        try mouse(.leftMouseDragged, end, in: view)
        try mouse(.leftMouseUp, end, in: view)
    }

    private func timed(_ count: Int, _ block: (Int) throws -> Void) rethrows -> [Double] {
        try (0 ..< count).map { index in
            let start = CACurrentMediaTime()
            try block(index)
            return (CACurrentMediaTime() - start) * 1000
        }
    }

    func testRegionFromLiveWindowThroughExport() async throws {
        let directory = try directory()
        guard #available(macOS 14.4, *) else { throw XCTSkip("Own-window capture requires macOS 14.4") }
        let source = NSWindow(contentRect: screen, styleMask: .borderless, backing: .buffered, defer: false)
        source.isReleasedWhenClosed = false
        source.backgroundColor = NSColor(white: 0.075, alpha: 1)
        let page = NSImageView(frame: CGRect(x: 110, y: 200, width: 760, height: 420))
        page.image = NSImage(cgImage: ScreenshotSnapshotSupport.sampleScreen(), size: page.bounds.size)
        source.contentView?.addSubview(page)
        source.orderFrontRegardless()
        defer { source.close() }
        let frozen = try await capture(source)
        source.orderOut(nil)
        let display = ScreenSnapshot.Display(id: 1, frame: screen, scale: CGFloat(frozen.width) / screen.width, image: frozen)
        let controller = ScreenshotOverlayController(pointerLocation: { .init(x: 100, y: 100) }, modifierFlags: { [] })
        var events: [ScreenshotOverlayEvent] = []
        controller.present(.init(displays: [display], windows: [])) { events.append($0) }
        defer { controller.dismiss() }
        let view = try XCTUnwrap(controller.views.first)
        let panel = try XCTUnwrap(controller.panels.first)
        try drag(.init(x: 80, y: 55), to: .init(x: 950, y: 520), in: view)
        XCTAssertEqual(events, [.committed])
        view.toolbarModel.perform(.tool(.rect))
        try drag(.init(x: 259, y: 328), to: .init(x: 344, y: 358), in: view)
        XCTAssertEqual(view.editor.selected?.size, 3)
        view.toolbarModel.perform(.tool(.arrow))
        try drag(.init(x: 564, y: 348), to: .init(x: 351, y: 344), in: view)
        view.toolbarModel.perform(.tool(.text))
        view.toolbarModel.perform(.color(.black))
        view.toolbarModel.perform(.textStyle(.background))
        let origin = CGPoint(x: 588, y: 208)
        try mouse(.leftMouseDown, origin, in: view)
        try mouse(.leftMouseUp, origin, in: view)
        let input = try XCTUnwrap(view.textView)
        input.insertText("核对订单金额", replacementRange: input.selectedRange())
        try send(Key.returnKey, "\r", to: panel)
        input.insertText("确认后再下载", replacementRange: input.selectedRange())
        XCTAssertEqual(input.string, "核对订单金额\n确认后再下载")
        let textWidth = ScreenshotAnnotation.textSize(input.string, fontSize: 14).width
        XCTAssertLessThanOrEqual(input.frame.width, textWidth + 2 * input.textContainerInset.width + 2)
        try ScreenshotSnapshotSupport.write(try await capture(panel), name: "01-region-typing")
        try send(Key.returnKey, "\r", .command, to: panel)
        XCTAssertNil(view.textView)
        let original = try XCTUnwrap(view.editor.selected)
        XCTAssertEqual(original.size, 14)
        try send(Key.keyC, "c", .control, to: panel)
        try send(Key.keyV, "v", .control, to: panel)
        let pasted = try XCTUnwrap(view.editor.selected)
        XCTAssertNotEqual(pasted.id, original.id)
        XCTAssertEqual(pasted.editableText?.text, original.editableText?.text)
        let center = CGPoint(x: pasted.frame.midX, y: pasted.frame.midY)
        let drop = CGPoint(x: center.x, y: center.y + 110)
        try drag(center, to: drop, in: view)
        view.toolbarModel.perform(.size(20))
        view.toolbarModel.perform(.color(.blue))
        let changed = try XCTUnwrap(view.editor.selected)
        XCTAssertEqual(changed.id, pasted.id)
        XCTAssertEqual(changed.size, 20)
        XCTAssertEqual(changed.editableText?.origin.y, try XCTUnwrap(pasted.editableText).origin.y + 110)
        XCTAssertEqual(view.editor.document.annotation(id: original.id), original)
        XCTAssertEqual(events, [.committed])
        try ScreenshotSnapshotSupport.write(try await capture(panel), name: "02-region-selected-copy")

        try send(Key.returnKey, "\r", to: panel)
        guard case let .finish(.copy, _, region, marks, _)? = events.last else { return XCTFail("No export") }
        XCTAssertEqual(marks.count, 4)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let output = ScreenshotOutput(pasteboard: { board })
        let pixels = try ScreenshotRenderer.render(display, crop: region, annotations: marks)
        let png = try ScreenshotImageExporter.png(pixels, scale: display.scale)
        XCTAssertTrue(output.copy(png))
        XCTAssertEqual(board.data(forType: .png), png)
        let saved = try output.save(png, in: directory, date: Date())
        XCTAssertEqual(try Data(contentsOf: saved), png)
        try png.write(to: directory.appendingPathComponent("03-region-export.png"))
        try FileManager.default.removeItem(at: saved)

        let start = CGPoint(x: changed.frame.midX, y: changed.frame.midY)
        try mouse(.leftMouseDown, start, in: view)
        let move: (Int) throws -> Void = { i in
            try self.mouse(.leftMouseDragged, .init(x: start.x + CGFloat(i % 25), y: start.y), in: view)
            panel.displayIfNeeded()
        }
        try move(0)
        let dragTimes = try timed(120, move)
        try mouse(.leftMouseUp, start, in: view)
        let writing = CGPoint(x: 795, y: 410)
        try mouse(.leftMouseDown, writing, in: view)
        try mouse(.leftMouseUp, writing, in: view)
        let field = try XCTUnwrap(view.textView)
        let inputTimes = timed(80) { _ in
            field.insertText("字", replacementRange: field.selectedRange())
            panel.displayIfNeeded()
        }
        XCTAssertEqual(field.string.count, 80)
        let exportTimes = try timed(30) { _ in
            let image = try ScreenshotRenderer.render(display, crop: region, annotations: marks)
            XCTAssertFalse(try ScreenshotImageExporter.png(image, scale: display.scale).isEmpty)
        }
        let samples = ["drag_ms": dragTimes, "insert_ms": inputTimes, "render_png_ms": exportTimes]
        try JSONEncoder().encode(samples).write(to: directory.appendingPathComponent("timings.json"))
    }

    func testRepeatedStartLeavesNativeOverlayReadyToFrame() async throws {
        let directory = try directory()
        guard #available(macOS 14.4, *) else { throw XCTSkip("Own-window capture requires macOS 14.4") }
        let display = ScreenSnapshot.Display(id: 1, frame: screen, scale: 1,
            image: ScreenshotSnapshotSupport.sampleScreen())
        let overlay = ScreenshotOverlayController(pointerLocation: { .init(x: 100, y: 100) }, modifierFlags: { [] })
        let capturer = FakeScreenCapturer(.success(.init(displays: [display], windows: [])))
        let coordinator = ScreenshotCoordinator(
            capture: capturer, permission: FakeScreenCapturePermission(granted: true), overlay: overlay,
            permissionGuide: ScreenshotPermissionGuideController(), toast: ScreenshotToastController(),
            output: ScreenshotOutput(), saveDirectory: { directory }
        )
        defer { coordinator.cancel() }
        coordinator.start()
        await coordinator.pendingTask?.value
        let view = try XCTUnwrap(overlay.views.first)
        let panel = try XCTUnwrap(overlay.panels.first)
        coordinator.start()
        XCTAssertEqual(coordinator.state, .selecting)
        XCTAssertNil(view.selection.rect)
        XCTAssertTrue(overlay.panels.first === panel)

        let start = CGPoint(x: 120, y: 130)
        let end = CGPoint(x: 800, y: 520)
        try mouse(.leftMouseDown, start, in: view)
        try mouse(.leftMouseDragged, end, in: view)
        coordinator.start()
        try mouse(.leftMouseUp, end, in: view)
        let region = CGRect(x: 120, y: 130, width: 680, height: 390)
        XCTAssertEqual(view.selection.rect, region)
        XCTAssertEqual(coordinator.state, .editing)
        coordinator.start()
        XCTAssertEqual(view.selection.rect, region)
        XCTAssertEqual(capturer.requests.count, 1)
        try ScreenshotSnapshotSupport.write(try await capture(panel), name: "06-region-after-repeat")
        try send(Key.escape, "\u{1b}", to: panel)
        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertTrue(overlay.panels.isEmpty)
    }

    func testLongImageScrollingAndEditing() async throws {
        _ = try directory()
        guard #available(macOS 14.4, *) else { throw XCTSkip("Own-window capture requires macOS 14.4") }
        let page = ScreenshotSnapshotSupport.sampleScreen()
        let context = try XCTUnwrap(CGContext(data: nil, width: page.width, height: page.height * 3,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for row in 0 ..< 3 {
            context.draw(page, in: CGRect(x: 0, y: row * page.height, width: page.width, height: page.height))
        }
        let image = try XCTUnwrap(context.makeImage())
        let display = ScreenSnapshot.Display(id: 1, frame: CGRect(x: 0, y: 0, width: image.width, height: image.height),
                                            scale: 1, image: image)
        let controller = ScreenshotLongImageEditorController()
        var events: [ScreenshotOverlayEvent] = []
        controller.present(display, on: screen) { events.append($0) }
        defer { controller.dismiss() }
        let view = try XCTUnwrap(controller.editorView)
        let panel = try XCTUnwrap(controller.panel)
        let canvas = view.canvas
        view.show(centeredAt: .init(x: 380, y: 630))
        canvas.perform(.tool(.text))
        let point = CGPoint(x: 490, y: 530)
        XCTAssertTrue(canvas.visibleRect.contains(point))
        try mouse(.leftMouseDown, point, in: canvas)
        try mouse(.leftMouseUp, point, in: canvas)
        let input = try XCTUnwrap(canvas.textView)
        input.insertText("核对收件地址", replacementRange: input.selectedRange())
        try send(Key.returnKey, "\r", to: panel)
        input.insertText("第二页", replacementRange: input.selectedRange())
        try send(Key.returnKey, "\r", .command, to: panel)
        let original = try XCTUnwrap(canvas.editor.selected)
        XCTAssertEqual(original.editableText?.text, "核对收件地址\n第二页")
        try send(Key.keyC, "c", .command, to: panel)
        try send(Key.keyV, "v", .command, to: panel)
        let pasted = try XCTUnwrap(canvas.editor.selected)
        XCTAssertNotEqual(pasted.id, original.id)
        let center = CGPoint(x: pasted.frame.midX, y: pasted.frame.midY)
        try drag(center, to: .init(x: center.x, y: center.y + 80), in: canvas)
        canvas.perform(.size(18))
        canvas.perform(.color(.blue))
        XCTAssertEqual(canvas.editor.document.annotation(id: original.id), original)
        let changed = try XCTUnwrap(canvas.editor.selected)
        XCTAssertEqual(changed.id, pasted.id)
        XCTAssertEqual(changed.size, 18)
        XCTAssertEqual(changed.editableText?.origin.y, try XCTUnwrap(pasted.editableText).origin.y + 80)
        XCTAssertTrue(events.isEmpty)
        try ScreenshotSnapshotSupport.write(try await capture(panel), name: "04-long-image")
        try send(Key.returnKey, "\r", to: panel)
        guard case let .finish(.copy, _, rect, marks, _)? = events.last else { return XCTFail("No long export") }
        XCTAssertEqual(rect, display.frame)
        XCTAssertEqual(marks.count, 2)
        let output = try ScreenshotRenderer.render(display, crop: rect, annotations: marks)
        XCTAssertEqual(output.height, 1260)
        try ScreenshotSnapshotSupport.write(output, name: "05-long-export")
    }
}

extension ScreenshotEditingAcceptanceTests {
    func testSpaceSavesToScreenshotHistoryWithoutChangingThePasteboard() async throws {
        let directory = try directory()
        guard #available(macOS 14.4, *) else { throw XCTSkip("Own-window capture requires macOS 14.4") }
        let workspace = directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let store = SQLiteClipboardHistoryStore(baseDir: workspace, notificationCenter: NotificationCenter())
        let monitor = ClipboardMonitor(store: store, isEnabled: { true })
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        XCTAssertTrue(board.setString("Keep this text", forType: .string))
        let changeCount = board.changeCount
        let display = ScreenshotSnapshotSupport.sampleDisplay()
        let overlay = ScreenshotOverlayController(pointerLocation: { .init(x: 100, y: 100) }, modifierFlags: { [] })
        let toast = ScreenshotToastController()
        defer { toast.hide() }
        let coordinator = ScreenshotCoordinator(
            capture: FakeScreenCapturer(.success(.init(displays: [display], windows: []))),
            permission: FakeScreenCapturePermission(granted: true), overlay: overlay,
            permissionGuide: ScreenshotPermissionGuideController(), toast: toast,
            output: ScreenshotOutput(pasteboard: { board }), saveDirectory: { workspace }
        )
        coordinator.onSavedWithoutCopy = DIContainer.screenCaptureHistoryWriter(monitor)
        defer { coordinator.cancel() }
        coordinator.start()
        await coordinator.pendingTask?.value
        let view = try XCTUnwrap(overlay.views.first)
        let panel = try XCTUnwrap(overlay.panels.first)
        try drag(.init(x: 80, y: 55), to: .init(x: 700, y: 370), in: view)
        try send(Key.space, " ", to: panel)
        await coordinator.pendingTask?.value
        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertEqual(board.changeCount, changeCount)
        XCTAssertEqual(board.string(forType: .string), "Keep this text")

        let entries = store.items(limit: 10).map(ClipboardFeed.entry(for:))
        let entry = try XCTUnwrap(ClipboardFeed.filter(entries, category: .screenshot, query: "").first)
        XCTAssertEqual(entry.sourceAppName, "Typeflux")
        let url = try XCTUnwrap(entry.imageURLs.first)
        let image = try XCTUnwrap(NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(image.width, 620)
        XCTAssertEqual(image.height, 315)

        try await captureScreenshotHistory(entries, savedURL: url)
    }

    @available(macOS 14.4, *)
    private func captureScreenshotHistory(_ entries: [ClipboardEntry], savedURL: URL) async throws {
        let suite = "ScreenshotEditingAcceptance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clipboard = ClipboardPanelController(settingsStore: SettingsStore(defaults: defaults)) { url, edge in
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: edge
            ] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return .init(images: [thumbnail], numbers: [], pages: 1)
        }
        let model = ClipboardPanelModel()
        model.reset(entries: entries)
        model.category = .screenshot
        clipboard.present(model)
        defer { clipboard.dismiss() }
        let historyPanel = try XCTUnwrap(clipboard.presentedWindow)
        try await SettingsBehaviorTestSupport.wait("the saved screenshot thumbnail") {
            clipboard.thumbnails.cache.image(for: savedURL, edge: CGFloat(ClipboardThumbnailProvider.listEdge)) != nil
        }
        try ScreenshotSnapshotSupport.write(try await capture(historyPanel), name: "space-save-screenshot-history")
    }
}
