import AppKit
import SwiftUI

/// The same annotation canvas used by screenshot capture, hosted over the live stitch preview.
@MainActor
final class ScreenshotStitchEditingSurface: NSView {
    private var preview: ScreenshotStitchModel.Preview
    private let canvas: ScreenshotAnnotationCanvasView
    private let cropOverlay = ScreenshotCropOverlayView()
    private var textView: ScreenshotAnnotationTextView?
    private var textOrigin = CGPoint.zero
    private var isPanning = false
    private var counterNotes: ScreenshotCounterNoteControls?
    private weak var noteOverlay: NSView?
    private var noteBackgroundIsDark: Bool?
    private var selectedCounter: ScreenshotAnnotation?
    private var projectedAnnotations: [ScreenshotAnnotation] = []
    var isEditingCounterNote: Bool { counterNotes?.editingID != nil }
    var imageBounds: CGRect { preview.annotationGeometry.bounds }
    weak var markup: ScreenshotStitchAnnotationSession?

    init(preview: ScreenshotStitchModel.Preview, markup: ScreenshotStitchAnnotationSession) {
        self.preview = preview
        self.markup = markup
        let rect = preview.annotationGeometry.bounds
        canvas = ScreenshotAnnotationCanvasView(frame: rect, source: preview.image)
        super.init(frame: rect)
        addSubview(canvas)
        addSubview(cropOverlay)
        setAccessibilityElement(true)
        setAccessibilityLabel(L("screenshot.stitch.preview"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    func update(_ preview: ScreenshotStitchModel.Preview) {
        if self.preview.image !== preview.image, markup?.editor.isDragging != true {
            finishText()
            finishCounterNote()
            self.preview = preview
            noteBackgroundIsDark = nil
            needsDisplay = true
            canvas.replaceSource(preview.image)
        }
        refresh()
    }

    func refresh() {
        guard let markup else { return }
        let zoom = enclosingScrollView?.magnification ?? 1
        let canvasModel = markup.canvasModel(for: preview, interactive: true, magnification: zoom)
        projectedAnnotations = canvasModel.annotations
        canvas.frame = imageBounds
        canvas.model = canvasModel
        cropOverlay.frame = imageBounds
        cropOverlay.model = ScreenshotCropOverlayView.Model(draft: markup.cropDraft, applied: nil,
                                                            scale: preview.outputScale)
        refreshCounterNotes()
        window?.invalidateCursorRects(for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        ScreenshotRenderer.drawImage(preview.image, in: imageBounds, context: context)
    }

    override func resetCursorRects() {
        let image = visibleRect.intersection(imageBounds)
        if !image.isEmpty { addCursorRect(image, cursor: isPanning ? .closedHand : .crosshair) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let markup else { return }
        finishText()
        finishCounterNote()
        window?.makeFirstResponder(self)
        if markup.isSpaceHeld {
            isPanning = true
            window?.invalidateCursorRects(for: self)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard imageBounds.contains(point) else { return }
        let reach = 10 / max(enclosingScrollView?.magnification ?? 1, 0.001)
        let shift = event.modifierFlags.contains(.shift)
        switch markup.press(at: point, clickCount: event.clickCount, shift: shift, reach: reach) {
        case let .beginText(origin):
            let style = markup.editor.style
            beginText(at: origin, text: "", fontSize: style.fontSize, style: style)
        case let .editText(id):
            if let annotation = markup.editor.document.annotation(id: id), let text = annotation.editableText {
                beginText(at: text.origin, text: text.text, fontSize: text.fontSize, style: annotation.style)
            }
        case .handled, .ignored: break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if isPanning, let scroll = enclosingScrollView {
            let clip = scroll.contentView
            let zoom = max(scroll.magnification, 0.001)
            let point = CGPoint(x: clip.bounds.minX - event.deltaX / zoom,
                                y: clip.bounds.minY - event.deltaY / zoom)
            let wanted = CGRect(origin: point, size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
            scroll.reflectScrolledClipView(clip)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        markup?.drag(to: point, shift: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) {
        if isPanning {
            isPanning = false
            window?.invalidateCursorRects(for: self)
            return
        }
        guard textView == nil, let markup else { return }
        markup.release(at: convert(event.locationInWindow, from: nil), shift: event.modifierFlags.contains(.shift))
        if let callout = markup.editor.calloutDraft, let text = callout.editableText {
            beginText(at: text.origin, text: text.text, fontSize: text.fontSize, style: callout.style)
        }
    }

    private func beginText(at origin: CGPoint, text: String, fontSize: CGFloat, style: ScreenshotAnnotationStyle) {
        let width = markup?.editor.selected?.textWrapWidth ?? max(fontSize, imageBounds.maxX - origin.x)
        let input = ScreenshotAnnotationTextView(text: text, at: origin, width: width, style: style, fontSize: fontSize)
        input.onCommit = { [weak self] in self?.finishText() }
        input.onCancel = { [weak self] in self?.cancelText() }
        textOrigin = origin
        textView = input
        markup?.typing(true)
        addSubview(input)
        window?.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        refresh()
    }

    func updateTextStyle() {
        guard let textView, let style = markup?.editor.shownStyle, let size = markup?.editor.shownSize else { return }
        textView.apply(style: style, fontSize: size)
    }

    func commitTextIfRequested(_ event: NSEvent) -> Bool { textView?.commitIfRequested(event) ?? false }

    func finishText() {
        guard let input = removeTextView() else { return }
        markup?.finishText(input.string, at: textOrigin, width: input.wrapWidth)
    }

    private func cancelText() {
        guard removeTextView() != nil else { return }
        markup?.cancelText()
    }

    func installCounterNotes(in overlay: NSView) {
        let controls = ScreenshotCounterNoteControls(in: overlay, footerIn: self)
        controls.onChange = { [weak self] in self?.refreshCounterNotes() }
        controls.onEdit = { [weak self] id, fromRow in self?.beginCounterNote(id, fromRow: fromRow) }
        controls.onAction = { [weak self] in self?.handleCounterNote($0) }
        noteOverlay = overlay
        counterNotes = controls
        refresh()
    }

    private func refreshCounterNotes() {
        guard let markup, let counterNotes else { return }
        let active = markup.isAnnotating && !markup.isCropping && !preview.showsUncroppedCanvas
        selectedCounter = nil
        var footerHeight: CGFloat = 0
        if active {
            if !markup.editor.isDragging, !markup.isTyping, !markup.isPickingColor,
               let selected = markup.editor.selected, selected.tool == .counter,
               imageBounds.intersects(selected.frame) {
                selectedCounter = selected
            }
            let notes = ScreenshotCounterNote.entries(in: projectedAnnotations, crop: imageBounds,
                editingID: counterNotes.editingID, draft: counterNotes.draft,
                placeholder: isEditingCounterNote ? L("screenshot.counterNote.emptyPreview") : "")
            if !notes.isEmpty, noteBackgroundIsDark == nil {
                let pixelScale = CGFloat(preview.image.height) / imageBounds.height
                noteBackgroundIsDark = ScreenshotCounterNoteLayout.prefersDarkBackground(preview.image, scale: pixelScale)
            }
            footerHeight = counterNotes.layoutDocumentFooter(notes: notes, below: imageBounds,
                                                             dark: noteBackgroundIsDark ?? false)
        } else {
            counterNotes.hidePreview()
        }
        let size = CGSize(width: imageBounds.width, height: imageBounds.height + footerHeight)
        if frame.size != size { setFrameSize(size) }
        layoutCounterNoteEditor()
    }

    func layoutCounterNoteEditor() {
        guard let noteOverlay, let counterNotes else { return }
        let selected = selectedCounter.map {
            let origin = convert(.zero as CGPoint, to: noteOverlay)
            let unit = convert(CGPoint(x: 1, y: 1), to: noteOverlay)
            return $0.mapped(by: CGAffineTransform(a: unit.x - origin.x, b: 0, c: 0, d: unit.y - origin.y,
                                                  tx: origin.x, ty: origin.y))
        }
        counterNotes.layoutDocumentEditor(near: selected)
    }

    private func beginCounterNote(_ id: UUID, fromRow: Bool = false) {
        guard let markup, let counterNotes, !markup.isCropping, !markup.editor.isDragging,
              !markup.isPickingColor,
              projectedAnnotations.contains(where: { $0.id == id && imageBounds.intersects($0.frame) }) else { return }
        finishText()
        finishCounterNote()
        markup.selectCounter(id)
        guard let counter = markup.editor.selected, counter.id == id,
              let number = markup.editor.document.counterNumber(of: id) else { return }
        counterNotes.open(id: id, label: ScreenshotAnnotation.counterLabel(number, as: counter.style.counterLabel),
                          color: counter.style.color, text: counter.counterNote ?? "", fromRow: fromRow)
        refreshCounterNotes()
        counterNotes.focusEditor()
    }

    func finishCounterNote(commit: Bool = true, clear: Bool = false) {
        guard let counterNotes, let id = counterNotes.editingID else { return }
        let text = clear ? "" : counterNotes.draft ?? ""
        let restoreFocus = counterNotes.isEditorFocused
        counterNotes.close()
        if restoreFocus { window?.makeFirstResponder(self) }
        if commit { markup?.setCounterNote(text, for: id) }
        refreshCounterNotes()
    }

    private func handleCounterNote(_ action: ScreenshotCounterNoteControls.EditAction) {
        switch action {
        case .commit: finishCounterNote()
        case .cancel: finishCounterNote(commit: false)
        case .clear: finishCounterNote(clear: true)
        case .next, .previous:
            guard let id = counterNotes?.editingID else { return }
            let visible = projectedAnnotations.filter { imageBounds.intersects($0.frame) }
            let target = ScreenshotCounterNote.neighbor(of: id, backward: action == .previous, in: visible)
            finishCounterNote()
            if let target, let counter = visible.first(where: { $0.id == target }) {
                scrollToVisible(counter.frame)
                beginCounterNote(target)
            }
        }
    }

    private func removeTextView() -> ScreenshotAnnotationTextView? {
        guard let input = textView else { return nil }
        textView = nil
        window?.makeFirstResponder(self)
        input.removeFromSuperview()
        return input
    }
}

struct ScreenshotStitchInitialZoom {
    private var needsFit = true

    mutating func takeFit(viewport: CGSize, canvas: CGSize, fitsWholeCanvas: Bool) -> CGFloat? {
        guard needsFit, viewport.width > 0, viewport.height > 0 else { return nil }
        needsFit = false
        return Self.fit(viewport: viewport, canvas: canvas, fitsWholeCanvas: fitsWholeCanvas)
    }

    static func fit(viewport: CGSize, canvas: CGSize, fitsWholeCanvas: Bool) -> CGFloat {
        let width = viewport.width / max(canvas.width, 1)
        let height = viewport.height / max(canvas.height, 1)
        return fitsWholeCanvas ? min(width, height) : max(width, height)
    }
}

@MainActor
final class ScreenshotStitchEditingScrollView: NSScrollView {
    let surface: ScreenshotStitchEditingSurface
    weak var markup: ScreenshotStitchAnnotationSession?
    private let noteOverlay = ScreenshotStitchNoteOverlay()
    private var initialZoom = ScreenshotStitchInitialZoom()
    private var fitsWholeCanvas: Bool
    private var previewIsReady: Bool

    init(preview: ScreenshotStitchModel.Preview, markup: ScreenshotStitchAnnotationSession, crop: Bool) {
        surface = ScreenshotStitchEditingSurface(preview: preview, markup: markup)
        self.markup = markup
        fitsWholeCanvas = crop
        previewIsReady = preview.showsUncroppedCanvas == crop
        super.init(frame: .zero)
        let clip = ScreenshotCenteringClipView()
        clip.drawsBackground = false
        contentView = clip
        documentView = surface
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = true
        scrollerStyle = .overlay
        autohidesScrollers = true
        allowsMagnification = true
        maxMagnification = 8
        minMagnification = 0.001
        markup.surface = surface
        markup.viewport = self
        noteOverlay.frame = contentView.frame
        addSubview(noteOverlay, positioned: .above, relativeTo: contentView)
        surface.installCounterNotes(in: noteOverlay)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        noteOverlay.frame = contentView.frame
        surface.layoutCounterNoteEditor()
        guard previewIsReady,
              let fit = initialZoom.takeFit(viewport: contentSize, canvas: surface.imageBounds.size,
                                            fitsWholeCanvas: fitsWholeCanvas) else { return }
        applyZoom(fit, fitting: true)
        if let point = markup?.takeFocusPoint() { center(point) }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        surface.layoutCounterNoteEditor()
    }

    func configure(crop: Bool, preview: ScreenshotStitchModel.Preview) {
        let wasReady = previewIsReady
        previewIsReady = preview.showsUncroppedCanvas == crop
        guard previewIsReady else { return }
        fitsWholeCanvas = crop
        surface.update(preview)
        if !wasReady { needsLayout = true }
    }

    func zoom(_ step: Int) {
        guard previewIsReady else { return }
        let factor = step == 0
            ? ScreenshotStitchInitialZoom.fit(viewport: contentSize, canvas: surface.imageBounds.size,
                                             fitsWholeCanvas: fitsWholeCanvas)
            : magnification * pow(1.25, Double(step))
        applyZoom(factor, fitting: step == 0)
    }

    private func applyZoom(_ factor: CGFloat, fitting: Bool) {
        setMagnification(min(max(factor, minMagnification), maxMagnification),
                         centeredAt: CGPoint(x: surface.visibleRect.midX, y: surface.visibleRect.midY))
        if fitting { center(CGPoint(x: surface.imageBounds.midX, y: fitsWholeCanvas ? surface.imageBounds.midY : 0)) }
        markup?.updateZoom(magnification)
        surface.refresh()
    }

    func center(_ point: CGPoint) {
        let clip = contentView
        let wanted = clip.bounds.offsetBy(dx: point.x - clip.bounds.midX, dy: point.y - clip.bounds.midY)
        clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
        reflectScrolledClipView(clip)
    }
}

/// The note controls stay legible at any zoom. Empty overlay space passes gestures through.
private final class ScreenshotStitchNoteOverlay: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        return target === self ? nil : target
    }
}

struct ScreenshotStitchEditorHost: NSViewRepresentable {
    let preview: ScreenshotStitchModel.Preview
    let markup: ScreenshotStitchAnnotationSession

    func makeNSView(context _: Context) -> ScreenshotStitchEditingScrollView {
        ScreenshotStitchEditingScrollView(preview: preview, markup: markup, crop: markup.isCropping)
    }

    func updateNSView(_ view: ScreenshotStitchEditingScrollView, context _: Context) {
        view.configure(crop: markup.isCropping, preview: preview)
    }
}

struct ScreenshotStitchMarksPreview: NSViewRepresentable {
    let preview: ScreenshotStitchModel.Preview
    let marks: ScreenshotAnnotationCanvasView.Model

    func makeNSView(context _: Context) -> ScreenshotAnnotationCanvasView {
        ScreenshotAnnotationCanvasView(frame: .zero, source: preview.image)
    }

    func updateNSView(_ canvas: ScreenshotAnnotationCanvasView, context _: Context) {
        canvas.replaceSource(preview.image)
        var model = marks
        model.drawingBounds = preview.annotationGeometry.bounds
        canvas.model = model
    }
}
