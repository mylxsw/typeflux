import AppKit
import SwiftUI
@testable import Typeflux
import XCTest

/// The editing half of the overlay: tools, keys, toolbar and text, wired to the real view.
@MainActor
final class ScreenshotEditorOverlayTests: XCTestCase {
    private typealias Key = ScreenshotOverlayView.Key

    private final class Measurer: ScreenshotTextHeightMeasuring {
        var height: CGFloat?
        private(set) var measured: [CGSize] = []

        func geometry(in image: CGImage) async throws -> ScreenshotTextGeometry {
            measured.append(CGSize(width: image.width, height: image.height))
            return .init(lines: [], height: height)
        }
    }

    private func makeView(width: CGFloat = 400, height: CGFloat = 300, scale: CGFloat = 2,
                          measurer: Measurer? = nil) -> (ScreenshotOverlayView,
                                                         () -> [ScreenshotOverlayView.LocalEvent]) {
        let display = ScreenSnapshot.Display(
            id: 1, frame: CGRect(x: 0, y: 0, width: width, height: height), scale: scale,
            image: ScreenCaptureTestSupport.image(width: Int(width * scale), height: Int(height * scale))
        )
        let view = ScreenshotOverlayView(display: display, windows: [], textMeasurer: measurer)
        var events: [ScreenshotOverlayView.LocalEvent] = []
        view.onEvent = { _, event in events.append(event) }
        return (view, { events })
    }

    private func frame(_ view: ScreenshotOverlayView, from start: CGPoint, to end: CGPoint) {
        view.mouseDown(at: start, clickCount: 1)
        view.mouseDragged(to: end)
        view.mouseUp(at: end)
    }

    private func drag(_ view: ScreenshotOverlayView, from start: CGPoint, to end: CGPoint, shift: Bool = false) {
        view.mouseDown(at: start, clickCount: 1, shift: shift)
        view.mouseDragged(to: end, shift: shift)
        view.mouseUp(at: end, shift: shift)
    }

    func testBackgroundRemovalPreviewToggleAndRegionInvalidation() async {
        let display = ScreenSnapshot.Display(id: 1, frame: CGRect(x: 400, y: 100, width: 400, height: 300), scale: 2,
                                             image: ScreenCaptureTestSupport.image(width: 800, height: 600))
        var receivedSize: CGSize?
        let done = expectation(description: "Processed crop")
        let result = ScreenCaptureTestSupport.image(width: 400, height: 300)
        let view = ScreenshotOverlayView(display: display, windows: [], backgroundProcessor: { image in
            receivedSize = CGSize(width: image.width, height: image.height)
            return result
        })
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 250, y: 200))
        view.backgroundRemoval.onChange = {
            view.refresh()
            if view.backgroundRemoval.image != nil { done.fulfill() }
        }
        view.perform(.toggleBackgroundRemoval)
        XCTAssertTrue(view.toolbarModel.state.isRemovingBackground)
        XCTAssertFalse(view.canScrollCapture)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(receivedSize, CGSize(width: 400, height: 300))
        XCTAssertTrue(view.toolbarModel.state.hasRemovedBackground)
        XCTAssertTrue(view.isAnnotating)
        view.perform(.toggleBackgroundRemoval)
        XCTAssertNil(view.backgroundRemoval.image)
        XCTAssertTrue(view.canScrollCapture)
        view.handleKeyDown(Key.arrowRight, modifiers: [])
        XCTAssertEqual(view.backgroundRemoval.region, view.selection.rect)
        view.releaseImage()
        XCTAssertNil(view.backgroundRemoval.image)
    }

    func testFinishingWaitsForBackgroundRemovalAndCancelDropsLateResult() async {
        var continuation: CheckedContinuation<CGImage, Error>?
        let began = expectation(description: "Processing")
        let display = ScreenSnapshot.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 1,
                                             image: ScreenCaptureTestSupport.image(width: 400, height: 300))
        let view = ScreenshotOverlayView(display: display, windows: [], backgroundProcessor: { _ in
            try await withCheckedThrowingContinuation { continuation = $0; began.fulfill() }
        })
        var events: [ScreenshotOverlayView.LocalEvent] = []
        view.onEvent = { _, event in events.append(event) }
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 250, y: 200))
        view.perform(.toggleBackgroundRemoval)
        await fulfillment(of: [began], timeout: 2)
        events.removeAll()
        view.finish(.copy)
        view.startScrollCapture()
        view.perform(.record)
        XCTAssertTrue(events.isEmpty)
        view.releaseImage()
        continuation?.resume(returning: display.image)
        await Task.yield()
        XCTAssertNil(view.backgroundRemoval.image)
    }

    func testDissolveDoesNotDelayCopyAndClosingRetiresItsLayers() async {
        let image = ScreenCaptureTestSupport.image(width: 400, height: 300)
        let display = ScreenSnapshot.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 300),
                                             scale: 1, image: image)
        let view = ScreenshotOverlayView(display: display, windows: [], backgroundProcessor: { $0 })
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.orderOut(nil) }
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 250, y: 200))
        let processed = expectation(description: "Processed")
        view.backgroundRemoval.onChange = {
            view.refresh()
            if view.backgroundRemoval.image != nil { processed.fulfill() }
        }
        view.perform(.toggleBackgroundRemoval)
        await fulfillment(of: [processed], timeout: 2)
        XCTAssertTrue(view.backgroundTransition.isTransitioning)
        var finished = false
        view.onEvent = { _, event in if case .finish(.copy, _, _) = event { finished = true } }
        view.finish(.copy)
        XCTAssertTrue(finished, "Export uses the finished image immediately, independent of the visual effect")
        view.releaseImage()
        XCTAssertFalse(view.backgroundTransition.isTransitioning)
        XCTAssertNil(view.backgroundTransition.result)
    }

    func testDrawnAnnotationsTravelWithTheFinishedRegion() {
        let (view, events) = makeView()
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 250, y: 200))
        let region = CGRect(x: 50, y: 50, width: 200, height: 150)

        XCTAssertTrue(view.handleKeyDown(ScreenshotAnnotationTool.rect.keyCode, modifiers: []))
        drag(view, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 120, y: 100))
        XCTAssertEqual(view.selection.rect, region, "Drawing leaves the region alone")
        XCTAssertTrue(view.handleKeyDown(Key.returnKey, modifiers: []))

        let box = ScreenshotAnnotation.Kind.rect(CGRect(x: 60, y: 60, width: 60, height: 40))
        guard case let .finish(.copy, rect, annotations)? = events().last else { return XCTFail("No finish") }
        XCTAssertEqual(rect, region)
        XCTAssertEqual(annotations.map(\.kind), [box])
    }

    func testUndoRedoDeleteAndArrowsOnTheSelection() {
        let (view, _) = makeView()
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 250, y: 200))
        view.handleKeyDown(ScreenshotAnnotationTool.counter.keyCode, modifiers: [])
        drag(view, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 100))
        XCTAssertEqual(view.editor.document.annotations.count, 1)

        XCTAssertTrue(view.handleKeyDown(Key.keyZ, modifiers: .command))
        XCTAssertTrue(view.editor.document.isEmpty)
        XCTAssertTrue(view.handleKeyDown(Key.keyZ, modifiers: [.command, .shift]))
        XCTAssertEqual(view.editor.document.annotations.count, 1)

        // Select it, move it with the arrows, then delete it.
        view.mouseDown(at: CGPoint(x: 100, y: 100), clickCount: 1)
        view.mouseUp(at: CGPoint(x: 100, y: 100))
        XCTAssertNotNil(view.editor.selected)
        XCTAssertTrue(view.handleKeyDown(Key.arrowRight, modifiers: .shift))
        XCTAssertEqual(view.editor.selected?.kind, .counter(center: CGPoint(x: 110, y: 100)))
        XCTAssertEqual(view.selection.rect, CGRect(x: 50, y: 50, width: 200, height: 150), "Not the region")
        XCTAssertTrue(view.handleKeyDown(Key.delete, modifiers: []))
        XCTAssertTrue(view.editor.document.isEmpty)
        XCTAssertTrue(view.handleKeyDown(Key.forwardDelete, modifiers: []), "Nothing left, still consumed")

        // With nothing selected, arrows move the region again.
        XCTAssertTrue(view.handleKeyDown(Key.arrowRight, modifiers: []))
        XCTAssertEqual(view.selection.rect?.minX, 51)
    }

    func testEditingKeysWaitForARegion() {
        let (view, _) = makeView()
        XCTAssertFalse(view.handleKeyDown(ScreenshotAnnotationTool.rect.keyCode, modifiers: []))
        XCTAssertFalse(view.handleKeyDown(Key.keyZ, modifiers: .command))
        XCTAssertNil(view.editor.tool)
    }

    func testOnceMarkingStartsAPressOutsideKeepsTheRegion() {
        let (view, events) = makeView()
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 150, y: 150))
        view.handleKeyDown(ScreenshotAnnotationTool.arrow.keyCode, modifiers: [])
        XCTAssertTrue(view.isAnnotating)

        drag(view, from: CGPoint(x: 300, y: 250), to: CGPoint(x: 350, y: 280))
        XCTAssertEqual(view.selection.rect, CGRect(x: 50, y: 50, width: 100, height: 100))
        XCTAssertTrue(view.editor.document.isEmpty, "Nothing is drawn outside the region")
        XCTAssertEqual(events(), [.committed])

        // The region's own handles still crop.
        drag(view, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 180, y: 170))
        XCTAssertEqual(view.selection.rect, CGRect(x: 50, y: 50, width: 130, height: 120))
    }

    func testWithoutAToolTheRegionStillMovesAndDoubleClickCopiesWithTheMarks() {
        let (view, events) = makeView()
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 150, y: 150))
        view.handleKeyDown(ScreenshotAnnotationTool.counter.keyCode, modifiers: [])
        drag(view, from: CGPoint(x: 70, y: 70), to: CGPoint(x: 70, y: 70))
        view.handleKeyDown(ScreenshotAnnotationTool.counter.keyCode, modifiers: [])
        XCTAssertNil(view.editor.tool)

        drag(view, from: CGPoint(x: 120, y: 120), to: CGPoint(x: 130, y: 120))
        XCTAssertEqual(view.selection.rect?.minX, 60, "No tool: dragging inside moves the region")

        view.mouseDown(at: CGPoint(x: 120, y: 120), clickCount: 2)
        guard case let .finish(.copy, _, annotations)? = events().last else { return XCTFail("No finish") }
        XCTAssertEqual(annotations.count, 1)
    }

    func testToolbarFollowsTheEditorAndItsButtonsAct() throws {
        let (view, events) = makeView()
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 250, y: 150))
        let toolbar = try XCTUnwrap(view.toolbar)
        XCTAssertFalse(toolbar.isHidden)
        XCTAssertGreaterThan(toolbar.frame.minY, 150 - ScreenshotOverlayView.toolbarShadowInset,
                             "Below the region")
        XCTAssertFalse(view.toolbarModel.state.showsOptions)
        let oneRow = toolbar.frame.height

        view.toolbarModel.perform(.tool(.mosaic))
        XCTAssertGreaterThan(toolbar.frame.height, oneRow, "The options row shows at once")
        XCTAssertEqual(view.editor.tool, .mosaic)
        XCTAssertTrue(view.toolbarModel.state.showsOptions)
        XCTAssertTrue(view.toolbarModel.state.showsMosaicOptions)
        view.toolbarModel.perform(.mosaicShape(.brush))
        view.toolbarModel.perform(.mosaicEffect(.blur))
        view.toolbarModel.perform(.mosaicStrength(.low))
        XCTAssertEqual(view.toolbarModel.state.mosaicShape, .brush)
        XCTAssertEqual(view.toolbarModel.state.mosaicEffect, .blur)
        XCTAssertEqual(view.toolbarModel.state.mosaicStrength, .low)

        view.toolbarModel.perform(.tool(.pen))
        view.toolbarModel.perform(.color(.green))
        view.toolbarModel.perform(.size(6))
        XCTAssertEqual(view.toolbarModel.state.style.color, .green)
        XCTAssertEqual(view.toolbarModel.state.style.size, 6)
        XCTAssertFalse(view.toolbarModel.state.canUndo)
        drag(view, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 90, y: 90))
        XCTAssertTrue(view.toolbarModel.state.canUndo)
        view.toolbarModel.perform(.undo)
        XCTAssertTrue(view.toolbarModel.state.canRedo)
        view.toolbarModel.perform(.redo)
        XCTAssertEqual(view.editor.document.annotations.count, 1)

        view.toolbarModel.perform(.copy)
        view.toolbarModel.perform(.save)
        view.toolbarModel.perform(.cancel)
        let region = CGRect(x: 50, y: 50, width: 200, height: 100)
        let marks = view.editor.document.annotations
        XCTAssertEqual(events(), [.committed, .finish(.copy, region, marks), .finish(.save, region, marks),
                                  .cancelled])

        // Hidden while the region is being resized.
        view.mouseDown(at: CGPoint(x: 250, y: 150), clickCount: 1)
        view.mouseDragged(to: CGPoint(x: 300, y: 200))
        XCTAssertTrue(toolbar.isHidden)
        view.mouseUp(at: CGPoint(x: 300, y: 200))
        XCTAssertFalse(toolbar.isHidden)
    }

    func testToolbarRendersBothRows() {
        func size(_ state: ScreenshotEditorToolbarModel.State) -> CGSize {
            NSHostingView(rootView: ScreenshotEditorToolbar(state: state) { _ in }).fittingSize
        }
        var state = ScreenshotEditorToolbarModel.State()
        let oneRow = size(state)
        XCTAssertGreaterThan(oneRow.width, 300)
        XCTAssertEqual(oneRow.height, ScreenshotEditorToolbar.barHeight, accuracy: 1)

        state.showsOptions = true
        let twoRows = size(state)
        XCTAssertGreaterThan(twoRows.height, oneRow.height + ScreenshotEditorToolbar.rowSpacing)
        state.showsOptions = false
        state.backgroundNoticeKey = "screenshot.background.noSubject"
        let errorNotice = size(state)
        XCTAssertGreaterThan(errorNotice.height, oneRow.height + 30)
        XCTAssertGreaterThanOrEqual(errorNotice.width, 360)
        state.backgroundNoticeKey = nil
        state.showsOptions = true
        state.showsMosaicOptions = true
        state.mosaicShape = .brush
        XCTAssertGreaterThan(size(state).height, oneRow.height)

        for tool in ScreenshotAnnotationTool.allCases {
            XCTAssertFalse(ScreenshotEditorToolbarModel.symbol(for: tool).isEmpty)
            XCTAssertTrue(ScreenshotEditorToolbarModel.help(for: tool).hasSuffix(tool.shortcut))
            XCTAssertNotEqual(L("screenshot.tool.\(tool.rawValue)"), "screenshot.tool.\(tool.rawValue)")
        }
        for effect in ScreenshotMosaic.Effect.allCases {
            XCTAssertFalse(ScreenshotEditorToolbarModel.symbol(for: effect).isEmpty)
        }
        for shape in ScreenshotAnnotationEditor.MosaicShape.allCases {
            XCTAssertFalse(ScreenshotEditorToolbarModel.symbol(for: shape).isEmpty)
        }
    }

    func testTypingTextThroughTheField() throws {
        let (view, _) = makeView()
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 350, y: 250))
        view.handleKeyDown(ScreenshotAnnotationTool.text.keyCode, modifiers: [])

        view.mouseDown(at: CGPoint(x: 100, y: 100), clickCount: 1)
        view.mouseUp(at: CGPoint(x: 100, y: 100))
        let field = try XCTUnwrap(view.textView)
        XCTAssertEqual(field.frame.minX, 100 - field.textContainerInset.width)
        XCTAssertEqual(field.frame.minY, 100 - field.textContainerInset.height)
        let emptyWidth = field.frame.width
        field.insertText("Peak in September", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertGreaterThan(field.frame.width, emptyWidth)
        let singleLineHeight = field.frame.height
        field.insertNewline(nil)
        XCTAssertGreaterThan(field.frame.height, singleLineHeight, "The blank line has room for its caret")
        field.insertText("第二行", replacementRange: field.selectedRange())
        XCTAssertTrue(view.textView === field)
        let commit = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                    timestamp: 0, windowNumber: 0, context: nil, characters: "\r",
                                                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: Key.returnKey))
        XCTAssertTrue(view.performKeyEquivalent(with: commit))
        XCTAssertFalse(view.handleKeyDown(Key.returnKey, modifiers: .command, isRepeat: true))
        XCTAssertNil(view.textView)
        XCTAssertNil(field.superview)
        XCTAssertEqual(view.editor.document.annotations.map(\.kind),
                       [.text(origin: CGPoint(x: 100, y: 100), "Peak in September\n第二行", fontSize: 14)])

        // Double-click edits it; esc keeps it as it was.
        view.mouseDown(at: CGPoint(x: 105, y: 105), clickCount: 2)
        let editing = try XCTUnwrap(view.textView)
        XCTAssertEqual(editing.string, "Peak in September\n第二行")
        editing.string = "Changed"
        editing.cancelOperation(nil)
        XCTAssertNil(view.textView)
        XCTAssertEqual(view.editor.document.annotations.count, 1)
        guard case let .text(_, text, _) = view.editor.document.annotations[0].kind else { return XCTFail("No text") }
        XCTAssertEqual(text, "Peak in September\n第二行")

        // A new press commits whatever is being typed.
        view.mouseDown(at: CGPoint(x: 200, y: 200), clickCount: 1)
        try XCTUnwrap(view.textView).string = "Second"
        view.mouseDown(at: CGPoint(x: 300, y: 220), clickCount: 1)
        XCTAssertEqual(view.editor.document.annotations.count, 2)
        view.cancelTextEditing()
        view.cancelTextEditing()
        view.endTextEditing()
        XCTAssertEqual(view.editor.document.annotations.count, 2)
    }

    func testSelectAnExistingOutlineAndChangeItsWidthThroughTheToolbar() throws {
        let (view, _) = makeView()
        frame(view, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 380, y: 260))
        view.perform(.tool(.rect))
        drag(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 150, y: 100))
        let first = try XCTUnwrap(view.editor.selected)
        drag(view, from: CGPoint(x: 180, y: 50), to: CGPoint(x: 270, y: 100))
        let second = try XCTUnwrap(view.editor.selected)
        XCTAssertFalse(view.handleKeyDown(Key.keyV, modifiers: []))
        view.mouseDown(at: CGPoint(x: 100, y: 50), clickCount: 1)
        view.mouseUp(at: CGPoint(x: 100, y: 50))
        XCTAssertEqual(view.editor.selectedID, first.id)
        XCTAssertEqual(view.editor.tool, .rect)
        view.toolbarModel.perform(.styleChange(began: true))
        view.toolbarModel.perform(.size(6))
        view.toolbarModel.perform(.size(8))
        view.toolbarModel.perform(.styleChange(began: false))
        XCTAssertEqual(view.editor.document.annotation(id: first.id)?.size, 8)
        XCTAssertEqual(view.editor.document.annotation(id: second.id), second)
        XCTAssertEqual(view.editor.toolStyles[.rect].size, 3)
        view.perform(.undo)
        XCTAssertEqual(view.editor.document.annotations, [first, second])

        // With the rectangle tool still active, empty space inside a frame accepts a new drawing.
        drag(view, from: CGPoint(x: 72, y: 70), to: CGPoint(x: 120, y: 85))
        XCTAssertEqual(view.editor.document.annotations.count, 3)
    }

    func testVisibleSliderResizesTheSelectedText() async throws {
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(attribute)
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(previous ?? false, forAttribute: attribute) }

        let (view, _) = makeView(width: 1000, height: 700, scale: 1)
        let panel = ScreenshotOverlayPanel(frame: view.bounds)
        panel.contentView = view
        panel.makeKeyAndOrderFront(nil)
        defer { panel.close() }
        frame(view, from: CGPoint(x: 40, y: 50), to: CGPoint(x: 900, y: 460))
        view.perform(.tool(.text))
        view.mouseDown(at: CGPoint(x: 100, y: 100), clickCount: 1)
        let input = try XCTUnwrap(view.textView)
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: Key.returnKey))
        input.insertText("First", replacementRange: input.selectedRange())
        panel.sendEvent(enter)
        input.insertText("Second", replacementRange: input.selectedRange())
        view.endTextEditing()
        let original = try XCTUnwrap(view.editor.selected)
        XCTAssertEqual(original.editableText?.text, "First\nSecond")
        let label = L("screenshot.edit.fontSize")
        func slider() -> NSObject? {
            SettingsBehaviorTestSupport.elements(in: panel).first {
                $0.role == NSAccessibility.Role.slider.rawValue &&
                    ($0.label == label || $0.value("accessibilityTitle") as? String == label)
            }?.object
        }
        try await SettingsBehaviorTestSupport.wait { slider() != nil }
        let control = try XCTUnwrap(slider())
        let action = NSSelectorFromString("accessibilityPerformIncrement")
        XCTAssertTrue(control.responds(to: action))
        typealias Increment = @convention(c) (AnyObject, Selector) -> Bool
        _ = unsafeBitCast(control.method(for: action), to: Increment.self)(control, action)
        let changed = try XCTUnwrap(view.editor.selected)
        XCTAssertEqual(changed.id, original.id)
        XCTAssertGreaterThan(changed.size, original.size)
        XCTAssertGreaterThan(changed.frame.height, original.frame.height)
        XCTAssertEqual(view.editor.toolStyles[.text].size, original.size)
    }

    func testTextEditingKeepsTheImageVisibleWithABlackAnnotationBackground() throws {
        let (view, _) = makeView()
        frame(view, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 280, y: 270))
        view.perform(.tool(.text))
        view.perform(.color(.black))
        view.perform(.textStyle(.background))
        view.mouseDown(at: CGPoint(x: 100, y: 100), clickCount: 1)
        let input = try XCTUnwrap(view.textView)
        input.insertText("Note", replacementRange: input.selectedRange())
        let background = try XCTUnwrap(input.backgroundColor.usingColorSpace(.deviceGray))
        let ink = try XCTUnwrap(input.textColor?.usingColorSpace(.deviceGray))
        XCTAssertLessThan(background.alphaComponent, 1)
        XCTAssertGreaterThan(background.whiteComponent * background.alphaComponent, 0.5)
        XCTAssertLessThan(ink.whiteComponent, 0.2)
        XCTAssertEqual(input.insertionPointColor, input.textColor)

        view.perform(.textStyle(.outline))
        XCTAssertEqual(input.backgroundColor.usingColorSpace(.deviceGray), background)
        view.perform(.textStyle(.background))
        view.endTextEditing()
        let annotation = try XCTUnwrap(view.editor.selected)
        XCTAssertEqual(annotation.style.color, .black)
        XCTAssertEqual(annotation.style.textStyle, .background)
        XCTAssertEqual(annotation.editableText?.text, "Note")
    }

    func testFontAndSizeChangesKeepTheCaretAndWrapAtTheCropEdge() throws {
        let (view, _) = makeView()
        frame(view, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 280, y: 270))
        view.perform(.tool(.text))
        view.mouseDown(at: CGPoint(x: 190, y: 80), clickCount: 1)
        let input = try XCTUnwrap(view.textView)
        let lineHeight = input.frame.height
        let text = "第一行，接下来是自动折行的文字。"
        input.insertText(text, replacementRange: input.selectedRange())
        XCTAssertGreaterThan(input.frame.height, lineHeight)
        view.endTextEditing()
        let original = try XCTUnwrap(view.editor.selected)
        view.mouseDown(at: CGPoint(x: 195, y: 85), clickCount: 2)
        let editing = try XCTUnwrap(view.textView)
        editing.setSelectedRange(NSRange(location: 2, length: 0))
        view.perform(.size(18))
        view.perform(.font(.mono))
        XCTAssertTrue(view.textView === editing)
        XCTAssertEqual(editing.selectedRange(), NSRange(location: 2, length: 0))
        XCTAssertEqual(editing.font?.pointSize, 18)
        view.endTextEditing()
        let changed = try XCTUnwrap(view.editor.selected)
        XCTAssertEqual(changed.id, original.id)
        XCTAssertEqual(changed.editableText?.text, text)
        XCTAssertEqual(changed.size, 18)
        XCTAssertEqual(changed.style.font, .mono)
        XCTAssertEqual(changed.textWrapWidth, 90)
        XCTAssertEqual(view.editor.toolStyles[.text].size, 14)
    }

    func testFinishingCommitsTheTextBeingTyped() throws {
        let (view, events) = makeView()
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 350, y: 250))
        view.toolbarModel.perform(.tool(.text))
        view.mouseDown(at: CGPoint(x: 100, y: 100), clickCount: 1)
        try XCTUnwrap(view.textView).string = "Note"
        let copyKey = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                     timestamp: 0, windowNumber: 0, context: nil, characters: "c",
                                                     charactersIgnoringModifiers: "c", isARepeat: false,
                                                     keyCode: Key.keyC))
        XCTAssertFalse(view.performKeyEquivalent(with: copyKey), "⌘C copies the typed text, not the screenshot")
        XCTAssertFalse(view.handleKeyDown(Key.space, modifiers: []), "Space belongs to the text annotation")
        XCTAssertEqual(events(), [.committed])

        XCTAssertFalse(view.handleKeyDown(Key.keyC, modifiers: .command))
        view.toolbarModel.perform(.copy)

        guard case let .finish(.copy, _, annotations)? = events().last else { return XCTFail("No finish") }
        XCTAssertEqual(annotations.count, 1)
    }

    func testTextCopiesPasteAsIndependentMovableAnnotations() throws {
        let (view, events) = makeView()
        let panel = ScreenshotOverlayPanel(frame: view.bounds)
        panel.contentView = view
        defer { panel.close() }
        frame(view, from: CGPoint(x: 30, y: 30), to: CGPoint(x: 380, y: 260))
        view.perform(.tool(.text))
        view.mouseDown(at: CGPoint(x: 80, y: 80), clickCount: 1)
        let field = try XCTUnwrap(view.textView)
        view.sensitiveInfo.onChange?()
        XCTAssertTrue(panel.firstResponder === field)
        field.string = "Note"
        view.endTextEditing()

        let original = try XCTUnwrap(view.editor.selected)
        func press(_ key: UInt16, _ letter: String, _ flags: NSEvent.ModifierFlags) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                       timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                                       characters: letter, charactersIgnoringModifiers: letter,
                                                       isARepeat: false, keyCode: key))
            XCTAssertTrue(panel.performKeyEquivalent(with: event))
        }
        let pasteboardVersion = NSPasteboard.general.changeCount
        try press(Key.keyC, "c", .command)
        try press(Key.keyV, "v", .command)
        let first = try XCTUnwrap(view.editor.selected)
        XCTAssertNotEqual(first.id, original.id)
        XCTAssertEqual(first.style, original.style)
        XCTAssertEqual(first.editableText?.text, "Note")

        let center = CGPoint(x: first.frame.midX, y: first.frame.midY)
        drag(view, from: center, to: CGPoint(x: center.x + 100, y: center.y + 30))
        let moved = try XCTUnwrap(view.editor.selected)
        XCTAssertEqual(moved.id, first.id)
        XCTAssertNotEqual(moved.frame, first.frame)
        try press(Key.keyV, "v", .control)
        let second = try XCTUnwrap(view.editor.selected)
        XCTAssertNotEqual(second.frame, first.frame)
        XCTAssertNotEqual(second.frame, moved.frame)
        XCTAssertEqual(view.editor.document.annotations, [original, moved, second])
        XCTAssertEqual(events(), [.committed])
        XCTAssertEqual(NSPasteboard.general.changeCount, pasteboardVersion)

        view.handleKeyDown(Key.keyZ, modifiers: .command)
        XCTAssertEqual(view.editor.document.annotations, [original, moved])
        view.handleKeyDown(Key.keyZ, modifiers: [.command, .shift])
        XCTAssertEqual(view.editor.document.annotations, [original, moved, second])
        view.handleKeyDown(Key.returnKey, modifiers: [])
        guard case let .finish(.copy, _, annotations)? = events().last else { return XCTFail("No export") }
        XCTAssertEqual(annotations, [original, moved, second])
    }

    func testMosaicsAreSizedToTheTextUnderThem() async throws {
        let measurer = Measurer()
        measurer.height = 40
        let (view, _) = makeView(scale: 2, measurer: measurer)
        frame(view, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 200, y: 200))
        view.handleKeyDown(ScreenshotAnnotationTool.mosaic.keyCode, modifiers: [])

        // Half of it hangs outside the region; only the part inside is measured.
        drag(view, from: CGPoint(x: 150, y: 50), to: CGPoint(x: 250, y: 80))

        try await MosaicGeometryIsolationTests.waitFor { view.mosaicPreparation.state != .preparing }
        XCTAssertEqual(measurer.measured, [CGSize(width: 100, height: 60)])
        XCTAssertEqual(view.editor.document.annotations.first?.mosaic?.textHeight, 20, "40 px on a 2× display")

        measurer.height = nil
        drag(view, from: CGPoint(x: 20, y: 120), to: CGPoint(x: 60, y: 160))
        try await MosaicGeometryIsolationTests.waitFor { view.mosaicPreparation.state != .preparing }
        XCTAssertNil(view.editor.document.annotations.last?.mosaic?.textHeight)

        let (unmeasured, _) = makeView()
        frame(unmeasured, from: .zero, to: CGPoint(x: 200, y: 200))
        unmeasured.handleKeyDown(ScreenshotAnnotationTool.mosaic.keyCode, modifiers: [])
        drag(unmeasured, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 60, y: 60))
        XCTAssertNil(unmeasured.editor.document.annotations.first?.mosaic?.textHeight)
    }

    func testCursorFollowsWhatAPressWouldDo() {
        let (view, _) = makeView()
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 250, y: 200))
        view.handleKeyDown(ScreenshotAnnotationTool.counter.keyCode, modifiers: [])
        drag(view, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 100))

        view.pointerMoved(to: CGPoint(x: 100, y: 100))
        XCTAssertEqual(NSCursor.current, .pointingHand)
        view.pointerMoved(to: CGPoint(x: 150, y: 150))
        XCTAssertEqual(NSCursor.current, .crosshair)
        view.handleKeyDown(ScreenshotAnnotationTool.text.keyCode, modifiers: [])
        view.pointerMoved(to: CGPoint(x: 150, y: 150))
        XCTAssertEqual(NSCursor.current, .iBeam)
        view.pointerMoved(to: CGPoint(x: 300, y: 295))
        XCTAssertEqual(NSCursor.current, .crosshair)
        XCTAssertEqual(view.selection.pointer, CGPoint(x: 300, y: 295))
    }

    func testToolbarCursorOverridesDrawingAndColorPicking() throws {
        let (view, _) = makeView(width: 1200, height: 800)
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        frame(view, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 1000, y: 400))
        let toolbar = try XCTUnwrap(view.toolbar)

        func hoverFirstButton() {
            toolbar.layoutSubtreeIfNeeded()
            let inset = ScreenshotOverlayView.toolbarShadowInset
            view.pointerMoved(to: CGPoint(x: toolbar.frame.minX + inset + 15,
                                          y: toolbar.frame.minY + inset + 15))
            XCTAssertEqual(NSCursor.current, .pointingHand)
        }

        hoverFirstButton()
        if ProcessInfo.processInfo.environment[ScreenshotSnapshotSupport.environmentKey] != nil {
            let bitmap = try XCTUnwrap(toolbar.bitmapImageRepForCachingDisplay(in: toolbar.bounds))
            toolbar.cacheDisplay(in: toolbar.bounds, to: bitmap)
            let cursor = NSCursor.current
            let inset = ScreenshotOverlayView.toolbarShadowInset
            let cursorFrame = CGRect(x: inset + 15 - cursor.hotSpot.x, y: inset + 15 - cursor.hotSpot.y,
                                     width: cursor.image.size.width, height: cursor.image.size.height)
            let preview = NSImage(size: toolbar.bounds.size, flipped: toolbar.isFlipped) { _ in
                bitmap.draw(in: toolbar.bounds, from: .zero, operation: .sourceOver, fraction: 1,
                            respectFlipped: true, hints: nil)
                cursor.image.draw(in: cursorFrame, from: .zero, operation: .sourceOver, fraction: 1,
                                  respectFlipped: true, hints: nil)
                return true
            }
            let image = try XCTUnwrap(preview.cgImage(forProposedRect: nil, context: nil, hints: nil))
            try ScreenshotSnapshotSupport.write(image, name: "gul-365-toolbar-hand-cursor")
        }
        for tool in ScreenshotAnnotationTool.allCases {
            view.toolbarModel.perform(.tool(tool))
            hoverFirstButton()
        }
        view.toolbarModel.perform(.pickColor)
        hoverFirstButton()
        view.pointerMoved(to: CGPoint(x: 500, y: 250))
        XCTAssertEqual(NSCursor.current, .crosshair)
        XCTAssertTrue(view.isPickingColor)
    }

    func testShiftOnRealEventsConstrainsTheShape() throws {
        let (view, _) = makeView()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless,
                              backing: .buffered, defer: true)
        defer { window.close() }
        window.isReleasedWhenClosed = false
        window.contentView = view
        frame(view, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 390, y: 290))
        view.handleKeyDown(ScreenshotAnnotationTool.rect.keyCode, modifiers: [])

        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: .shift, timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1))
        }
        // Window coordinates grow upward: (20, 280) is (20, 20) in the view.
        view.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 20, y: 280)))
        view.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 120, y: 260)))
        view.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 120, y: 260)))

        XCTAssertEqual(view.editor.document.annotations.first?.frame, CGRect(x: 20, y: 20, width: 100, height: 100))
    }

    func testControllerHandsOverAnnotationsInGlobalPoints() {
        let snapshot = ScreenSnapshot(displays: [
            .init(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 200, height: 100)),
            .init(id: 2, frame: CGRect(x: 200, y: 0, width: 300, height: 150), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 300, height: 150))
        ], windows: [])
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 150 }, pointerLocation: { .zero },
                                                     textMeasurer: Measurer())
        var events: [ScreenshotOverlayEvent] = []
        controller.present(snapshot) { events.append($0) }
        defer { controller.dismiss() }
        let view = controller.views[1]
        frame(view, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 110))
        view.handleKeyDown(ScreenshotAnnotationTool.counter.keyCode, modifiers: [])
        drag(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 50, y: 50))
        view.handleKeyDown(Key.keyS, modifiers: .command)

        guard case let .finish(.save, displayID, rect, annotations, _)? = events.last else { return XCTFail("No finish") }
        XCTAssertEqual(displayID, 2)
        XCTAssertEqual(rect, CGRect(x: 210, y: 10, width: 100, height: 100))
        XCTAssertEqual(annotations.map(\.kind), [.counter(center: CGPoint(x: 250, y: 50))])
    }

    func testAnotherDisplayCannotTakeTheRegionWhileOneIsMarkedUp() {
        let snapshot = ScreenSnapshot(displays: [
            .init(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 200, height: 100)),
            .init(id: 2, frame: CGRect(x: 200, y: 0, width: 300, height: 150), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 300, height: 150))
        ], windows: [])
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 150 }, pointerLocation: { .zero })
        controller.present(snapshot) { _ in }
        defer { controller.dismiss() }
        let (first, second) = (controller.views[0], controller.views[1])
        frame(first, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 90))
        first.handleKeyDown(ScreenshotAnnotationTool.rect.keyCode, modifiers: [])

        frame(second, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 90))
        second.selectAll()
        XCTAssertNil(second.selection.rect, "Ignored while the first display is marked up")
        XCTAssertEqual(first.selection.rect, CGRect(x: 10, y: 10, width: 100, height: 80))

        first.handleKeyDown(ScreenshotAnnotationTool.rect.keyCode, modifiers: [])
        frame(second, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 90))
        XCTAssertNotNil(second.selection.rect, "With the tool put down and nothing drawn, it can move")
        XCTAssertNil(first.selection.rect)
    }

    func testTheToolbarsShadowMarginLetsPressesThrough() throws {
        let (view, _) = makeView()
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        defer { window.close() }
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 250, y: 150))
        let toolbar = try XCTUnwrap(view.toolbar)
        toolbar.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let inset = ScreenshotOverlayView.toolbarShadowInset

        XCTAssertNil(toolbar.hitTest(CGPoint(x: toolbar.frame.minX + inset / 2, y: toolbar.frame.midY)))
        let firstButton = CGPoint(x: toolbar.frame.minX + inset + 15, y: toolbar.frame.minY + inset + 15)
        XCTAssertNotNil(toolbar.hitTest(firstButton))
        view.pointerMoved(to: firstButton)
        XCTAssertEqual(NSCursor.current, .pointingHand)
        view.pointerMoved(to: CGPoint(x: toolbar.frame.minX + inset / 2, y: toolbar.frame.midY))
        XCTAssertEqual(NSCursor.current, .crosshair)

        view.mouseDown(at: CGPoint(x: 10, y: 10), clickCount: 1)
        XCTAssertFalse(toolbar.isHidden)
        view.mouseDragged(to: CGPoint(x: 30, y: 30))
        XCTAssertTrue(toolbar.isHidden)
        view.pointerMoved(to: firstButton)
        XCTAssertEqual(NSCursor.current, .crosshair)
    }

    func testTheOptionsRowShowsTheSelectedMarksStyle() {
        let (view, _) = makeView()
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 350, y: 250))
        view.toolbarModel.perform(.tool(.mosaic))
        view.toolbarModel.perform(.mosaicShape(.brush))
        view.toolbarModel.perform(.mosaicEffect(.blur))
        drag(view, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 100))
        view.toolbarModel.perform(.tool(.rect))
        view.toolbarModel.perform(.color(.green))
        drag(view, from: CGPoint(x: 100, y: 150), to: CGPoint(x: 200, y: 220))
        view.toolbarModel.perform(.tool(.mosaic))
        view.toolbarModel.perform(.mosaicShape(.rect))
        view.toolbarModel.perform(.mosaicEffect(.solid))
        view.toolbarModel.perform(.color(.white))
        XCTAssertEqual(view.toolbarModel.state.style.color, .white)

        // Select the green box: the row shows green.
        view.mouseDown(at: CGPoint(x: 100, y: 180), clickCount: 1)
        view.mouseUp(at: CGPoint(x: 100, y: 180))
        XCTAssertEqual(view.toolbarModel.state.style.color, .green)

        // Select the blurred brush: the row shows its options.
        view.mouseDown(at: CGPoint(x: 150, y: 100), clickCount: 1)
        view.mouseUp(at: CGPoint(x: 150, y: 100))
        XCTAssertTrue(view.toolbarModel.state.showsMosaicOptions)
        XCTAssertEqual(view.toolbarModel.state.mosaicShape, .brush)
        XCTAssertEqual(view.toolbarModel.state.mosaicEffect, .blur)
    }

    // MARK: Scrolling capture

    func testSHandsTheRegionToAScrollingCaptureOnlyBeforeMarking() {
        let (view, events) = makeView()
        XCTAssertFalse(view.handleKeyDown(Key.keyS, modifiers: []), "No region yet")
        frame(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 250, y: 150))
        let region = CGRect(x: 50, y: 50, width: 200, height: 100)
        XCTAssertTrue(view.canScrollCapture)
        XCTAssertTrue(view.toolbarModel.state.canScrollCapture)
        XCTAssertTrue(view.toolbarModel.state.showsScrollCapture)

        XCTAssertTrue(view.handleKeyDown(Key.keyS, modifiers: []))
        view.toolbarModel.perform(.scrollCapture)
        XCTAssertEqual(events(), [.committed, .scroll(region), .scroll(region)])

        // A tool alone is fine; a mark is not, since the capture starts over.
        view.handleKeyDown(ScreenshotAnnotationTool.rect.keyCode, modifiers: [])
        XCTAssertTrue(view.canScrollCapture)
        drag(view, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 120, y: 100))
        XCTAssertFalse(view.canScrollCapture)
        XCTAssertFalse(view.toolbarModel.state.canScrollCapture)
        XCTAssertTrue(view.handleKeyDown(Key.keyS, modifiers: []))
        view.toolbarModel.perform(.scrollCapture)
        XCTAssertEqual(events().filter { if case .scroll = $0 { true } else { false } }.count, 2)
    }

    func testControllerStartsAScrollingCaptureInGlobalPoints() {
        let snapshot = ScreenSnapshot(displays: [
            .init(id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 100), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 200, height: 100)),
            .init(id: 2, frame: CGRect(x: 200, y: 0, width: 300, height: 150), scale: 1,
                  image: ScreenCaptureTestSupport.image(width: 300, height: 150))
        ], windows: [])
        let controller = ScreenshotOverlayController(primaryDisplayHeight: { 150 }, pointerLocation: { .zero })
        var events: [ScreenshotOverlayEvent] = []
        controller.present(snapshot) { events.append($0) }
        defer { controller.dismiss() }

        controller.startScrollCapture()
        XCTAssertTrue(events.isEmpty, "No region yet")
        frame(controller.views[1], from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 60))
        controller.startScrollCapture()

        XCTAssertEqual(events.last, .scroll(displayID: 2, rect: CGRect(x: 210, y: 10, width: 100, height: 50)))
    }

    func testTheScrollingCaptureButtonCanBeLeftOut() {
        func width(_ state: ScreenshotEditorToolbarModel.State) -> CGFloat {
            NSHostingView(rootView: ScreenshotEditorToolbar(state: state) { _ in }).fittingSize.width
        }
        var state = ScreenshotEditorToolbarModel.State()
        let with = width(state)
        state.canScrollCapture = false
        XCTAssertEqual(width(state), with, accuracy: 0.5, "Disabled, still there")
        state.showsScrollCapture = false
        XCTAssertLessThan(width(state), with)
        XCTAssertNotEqual(L("screenshot.tool.scroll"), "screenshot.tool.scroll")
    }
}
