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
            self.preview = preview
            frame.size = preview.annotationGeometry.bounds.size
            needsDisplay = true
            canvas.replaceSource(preview.image)
        }
        canvas.frame = bounds
        cropOverlay.frame = bounds
        refresh()
    }

    func refresh() {
        guard let markup else { return }
        let zoom = enclosingScrollView?.magnification ?? 1
        canvas.model = markup.canvasModel(for: preview, interactive: true, magnification: zoom)
        cropOverlay.model = ScreenshotCropOverlayView.Model(draft: markup.cropDraft, applied: nil, scale: preview.outputScale)
        window?.invalidateCursorRects(for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        ScreenshotRenderer.drawImage(preview.image, in: bounds, context: context)
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: isPanning ? .closedHand : .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        guard let markup else { return }
        finishText()
        window?.makeFirstResponder(self)
        if markup.isSpaceHeld {
            isPanning = true
            window?.invalidateCursorRects(for: self)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let reach = 10 / max(enclosingScrollView?.magnification ?? 1, 0.001)
        switch markup.press(at: point, clickCount: event.clickCount, shift: event.modifierFlags.contains(.shift), reach: reach) {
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
        let width = markup?.editor.selected?.textWrapWidth ?? max(fontSize, bounds.maxX - origin.x)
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        guard previewIsReady,
              let fit = initialZoom.takeFit(viewport: contentSize, canvas: surface.bounds.size,
                                            fitsWholeCanvas: fitsWholeCanvas) else { return }
        applyZoom(fit, fitting: true)
        if let point = markup?.takeFocusPoint() { center(point) }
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
            ? ScreenshotStitchInitialZoom.fit(viewport: contentSize, canvas: surface.bounds.size,
                                             fitsWholeCanvas: fitsWholeCanvas)
            : magnification * pow(1.25, Double(step))
        applyZoom(factor, fitting: step == 0)
    }

    private func applyZoom(_ factor: CGFloat, fitting: Bool) {
        setMagnification(min(max(factor, minMagnification), maxMagnification),
                         centeredAt: CGPoint(x: surface.visibleRect.midX, y: surface.visibleRect.midY))
        if fitting { center(CGPoint(x: surface.bounds.midX, y: fitsWholeCanvas ? surface.bounds.midY : 0)) }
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
