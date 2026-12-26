import AppKit

/// Draws the annotations over the frozen display, clipped to the chosen region, with the
/// same `ScreenshotRenderer` code the export uses. The frozen image itself stays in the
/// overlay's layer; this view only adds mosaics and marks on top. It only draws; the
/// overlay view under it takes the input.
@MainActor
final class ScreenshotAnnotationCanvasView: NSView {
    struct Model: Equatable {
        var crop: CGRect?
        var annotations: [ScreenshotAnnotation] = []
        var mosaicClips: [UUID: CGRect] = [:]
        /// When a host fits the image, marks and the mosaic source stay in these coordinates.
        var drawingBounds: CGRect?
        var usesAccentSelection = false
        var handleScale: CGFloat = 1
        /// The selected annotation's frame, outlined with a dashed line.
        var selection: CGRect?
        var handles: [CGPoint] = []
        /// The round handle that bends a curved or elbow arrow.
        var bendHandle: CGPoint?
    }

    private struct PatchKey: Equatable {
        var mosaic: ScreenshotMosaic
        var color: ScreenshotAnnotationStyle.Color
        var crop: CGRect
    }

    var suppressesBackgroundPreview = false {
        didSet { if suppressesBackgroundPreview != oldValue { needsDisplay = true } }
    }

    var backgroundRemovedImage: CGImage? {
        didSet {
            if backgroundRemovedImage !== oldValue {
                patches = [:]
                needsDisplay = true
            }
        }
    }

    var model = Model() {
        didSet { if model != oldValue { needsDisplay = true } }
    }

    /// The frozen display, read by mosaics.
    private var source: CGImage?
    /// Mosaic pixels by annotation, kept while the mosaic and the region stay the same.
    private var patches: [UUID: (key: PatchKey, patch: ScreenshotRenderer.MosaicPatch?)] = [:]
    private(set) var patchComputations = 0

    init(frame: CGRect, source: CGImage) {
        self.source = source
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func replaceSource(_ image: CGImage) {
        guard source !== image else { return }
        source = image
        patches = [:]
        needsDisplay = true
    }

    func releaseImage() {
        backgroundRemovedImage = nil
        source = nil
        patches = [:]
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if model.drawingBounds != nil { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if let drawingBounds = model.drawingBounds, !drawingBounds.isEmpty {
            context.scaleBy(x: bounds.width / drawingBounds.width, y: bounds.height / drawingBounds.height)
            context.translateBy(x: -drawingBounds.minX, y: -drawingBounds.minY)
        }
        drawContents(in: context)
    }

    /// Everything this view shows, into a context in the display's points with y growing downward.
    func drawContents(in context: CGContext) {
        let ids = Set(model.annotations.map(\.id))
        patches = patches.filter { ids.contains($0.key) }
        guard let crop = model.crop else { return }
        context.saveGState()
        context.clip(to: crop)
        if let image = backgroundRemovedImage, !suppressesBackgroundPreview {
            Self.drawTransparencyGrid(in: crop, context: context)
            ScreenshotRenderer.drawImage(image, in: crop, context: context)
        }
        for annotation in model.annotations {
            guard let mosaic = annotation.mosaic,
                  let patch = patch(for: annotation.id, mosaic: mosaic, color: annotation.style.color,
                                    crop: model.mosaicClips[annotation.id]?.intersection(crop) ?? crop)
            else { continue }
            ScreenshotRenderer.drawImage(patch.image, in: patch.rect, context: context)
        }
        ScreenshotRenderer.draw(model.annotations, in: context)
        context.restoreGState()
        if let selection = model.selection { drawSelection(selection, in: context) }
    }

    static func drawTransparencyGrid(in rect: CGRect, context: CGContext) {
        let side: CGFloat = 8
        context.setFillColor(NSColor(white: 0.78, alpha: 1).cgColor)
        context.fill(rect)
        context.setFillColor(NSColor(white: 0.94, alpha: 1).cgColor)
        for row in 0 ..< Int(ceil(rect.height / side)) {
            for column in 0 ..< Int(ceil(rect.width / side)) where (row + column).isMultiple(of: 2) {
                context.fill(CGRect(x: rect.minX + CGFloat(column) * side,
                                    y: rect.minY + CGFloat(row) * side, width: side, height: side))
            }
        }
    }

    private func patch(for id: UUID, mosaic: ScreenshotMosaic, color: ScreenshotAnnotationStyle.Color,
                       crop: CGRect) -> ScreenshotRenderer.MosaicPatch? {
        let key = PatchKey(mosaic: mosaic, color: color, crop: crop)
        if let cached = patches[id], cached.key == key { return cached.patch }
        guard let source = backgroundRemovedImage ?? source else { return nil }
        patchComputations += 1
        let sourceFrame = model.drawingBounds ?? CGRect(origin: .zero, size: bounds.size)
        let patch = ScreenshotRenderer.mosaicPatch(for: mosaic, color: color, source: source,
                                                   sourceFrame: backgroundRemovedImage == nil ? sourceFrame : crop,
                                                   crop: crop)
        patches[id] = (key, patch)
        return patch
    }

    private func drawSelection(_ frame: CGRect, in context: CGContext) {
        context.saveGState()
        let outline = frame.insetBy(dx: -4 * model.handleScale, dy: -4 * model.handleScale)
        context.setLineWidth(1)
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.5).cgColor)
        context.stroke(outline)
        let outlineColor = model.usesAccentSelection ? ScreenshotOverlayChromeView.accent : .white
        context.setStrokeColor(outlineColor.cgColor)
        context.setLineDash(phase: 0, lengths: [4, 3])
        context.stroke(outline)
        context.restoreGState()
        let size = ScreenshotOverlayChromeView.handleSize * model.handleScale
        for handle in model.handles {
            let rect = CGRect(x: handle.x - size / 2, y: handle.y - size / 2, width: size, height: size)
            context.setFillColor(NSColor.white.cgColor)
            context.fill(rect)
            context.setStrokeColor(ScreenshotOverlayChromeView.accent.cgColor)
            context.setLineWidth(1.5)
            context.stroke(rect)
        }
        if let bend = model.bendHandle {
            let rect = CGRect(x: bend.x - size / 2 - model.handleScale, y: bend.y - size / 2 - model.handleScale,
                              width: size + 2 * model.handleScale, height: size + 2 * model.handleScale)
            context.setFillColor(NSColor.white.cgColor)
            context.fillEllipse(in: rect)
            context.setStrokeColor(ScreenshotOverlayChromeView.accent.cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: rect)
        }
    }
}
