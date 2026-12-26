import SwiftUI

/// The joined image as it will be copied, with the selected image outlined and its top and bottom edges
/// draggable to cut rows off it; under it, the canvas's size or what was done to the selected image.
struct ScreenshotStitchPreview: View {
    /// Room around the canvas, for its handles and shadow.
    static let margin: CGFloat = 20

    @ObservedObject var model: ScreenshotStitchModel
    var focus: FocusState<ScreenshotStitchCanvasFields.Field?>.Binding
    let add: () -> Void

    struct TrimDrag: Equatable {
        var id: UUID
        var top: Int
        var bottom: Int
        /// Preview points per source row when the drag began.
        var pointsPerRow: CGFloat

        /// The cuts after dragging the top or bottom edge `translation` points down.
        func trims(after translation: CGFloat, top isTop: Bool) -> (top: Int, bottom: Int) {
            let rows = Int((translation / max(pointsPerRow, 0.0001)).rounded())
            return isTop ? (top + rows, bottom) : (top, bottom - rows)
        }
    }

    /// One edge of one image.
    struct Edge: Equatable {
        var id: UUID
        var top: Bool
    }

    /// A move or corner resize of one image. Frames are in unreduced output pixels from the canvas
    /// origin; the drag converts pointer points with the zoom captured when it began.
    struct PlacementDrag: Equatable {
        enum Kind: Equatable {
            case move, resize
        }

        var id: UUID
        var kind: Kind
        var startFrame: CGRect
        var currentFrame: CGRect
        var pointsPerPixel: CGFloat

        func frame(after translation: CGSize) -> CGRect {
            let dx = translation.width / max(pointsPerPixel, 0.0001)
            let dy = translation.height / max(pointsPerPixel, 0.0001)
            switch kind {
            case .move:
                return startFrame.offsetBy(dx: dx, dy: dy)
            case .resize:
                let widthScale = (startFrame.width + dx) / max(startFrame.width, 0.0001)
                let heightScale = (startFrame.height + dy) / max(startFrame.height, 0.0001)
                let scale = max(0.05, abs(widthScale - 1) >= abs(heightScale - 1) ? widthScale : heightScale)
                return CGRect(x: startFrame.minX, y: startFrame.minY,
                              width: max(1, startFrame.width * scale), height: max(1, startFrame.height * scale))
            }
        }
    }

    /// How the canvas's coordinates (the automatic canvas's unreduced pixels) are shown: `extent` fills `fitted`.
    struct Viewport: Equatable {
        var extent: CGRect
        var fitted: CGRect

        var scale: CGFloat { extent.width > 0 ? fitted.width / extent.width : 1 }

        func frame(_ rect: CGRect) -> CGRect {
            ScreenshotStitchPreview.mapPlacement(rect, in: fitted, outputSize: extent.size, origin: extent.origin)
        }
    }

    @State private var trimDrag: TrimDrag?
    @State private var placementDrag: PlacementDrag?
    @State private var draggedTop = true
    @State private var hoveredEdge: Edge?
    @State private var canvasDrag: ScreenshotStitchCanvasFrame.Drag?
    /// The viewport when the canvas's drag began: the images stay in place under the pointer until it ends.
    @State private var frozen: Viewport?
    @State private var isHovering = false

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height - Self.margin * 2 - ScreenshotStitchMetrics.infoHeight
            let size = CGSize(width: max(geometry.size.width - Self.margin * 2, 1), height: max(height, 1))
            VStack(spacing: 0) {
                canvas(in: size)
                    .padding(Self.margin)
                info(in: size)
                    .padding(.horizontal, 16)
                    .frame(height: ScreenshotStitchMetrics.infoHeight)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("screenshot.stitch.preview"))
    }

    private func canvas(in size: CGSize) -> some View {
        ZStack {
            if let preview = model.preview, !model.isEmpty, !preview.showsUncroppedCanvas {
                let viewport = viewport(of: preview, in: size)
                let shown = viewport.frame(preview.extent)
                let isResizing = canvasDrag != nil || preview.isAdjusting
                let canvas = viewport.frame(isResizing ? model.canvasRect : preview.canvasRect)
                image(preview, in: shown, canvas: canvas)
                if !isResizing {
                    let factor = shown.width / max(CGFloat(preview.image.width), 1)
                    ForEach(Array(preview.ids.enumerated()), id: \.element) { index, id in
                        if index < preview.frames.count {
                            let frame = placementDrag?.id == id
                                ? viewport.frame(placementDrag!.currentFrame)
                                : Self.map(preview.frames[index], factor: factor, in: shown)
                            itemArea(id: id, index: index, frame: frame, scale: viewport.scale)
                        }
                    }
                }
                // A selected image shows its own handles instead.
                if model.selection == nil || canvasDrag != nil {
                    ScreenshotStitchCanvasFrame(
                        frame: canvas, isVisible: isHovering || focus.wrappedValue != nil || canvasDrag != nil,
                        onDrag: { resizeCanvas($0, by: $1, viewport: viewport) }, onEnd: endResizingCanvas
                    )
                }
                if canvasDrag != nil { sizeBadge(above: canvas, in: size) }
            } else if model.isEmpty, model.pendingCount == 0 {
                ScreenshotStitchEmptyState {
                    TFButton(title: L("screenshot.stitch.add"), systemImage: "plus", action: add)
                }
            }
            if model.pendingCount > 0 || (model.preview == nil && !model.isEmpty) || model.isExporting {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: size.width, height: size.height)
        // A canvas dragged past the preview must not cover the columns; handles and the shadow still fit.
        .clipShape(Rectangle().inset(by: -Self.margin))
        .contentShape(Rectangle().inset(by: -12))
        .onHover { isHovering = $0 }
        .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
            guard let preview = model.preview else { return }
            let shown = viewport(of: preview, in: size).frame(preview.extent)
            guard shown.contains(tap.location), shown.width > 0, shown.height > 0 else { return }
            let bounds = preview.annotationGeometry.bounds
            model.markup.synchronize()
            model.markup.activateMark(at: CGPoint(x: (tap.location.x - shown.minX) * bounds.width / shown.width,
                                                  y: (tap.location.y - shown.minY) * bounds.height / shown.height))
        })
    }

    private func viewport(of preview: ScreenshotStitchModel.Preview, in size: CGSize) -> Viewport {
        if canvasDrag != nil || preview.isAdjusting, let frozen { return frozen }
        let pixels = CGSize(width: preview.image.width, height: preview.image.height)
        return Viewport(extent: preview.extent, fitted: Self.fit(pixels, in: CGRect(origin: .zero, size: size)))
    }

    private func resizeCanvas(_ handle: ScreenshotStitchCanvas.Handle, by translation: CGSize, viewport: Viewport) {
        let drag: ScreenshotStitchCanvasFrame.Drag
        if let canvasDrag {
            drag = canvasDrag
        } else {
            model.beginCanvasAdjustment()
            frozen = viewport
            drag = .init(handle: handle, start: model.canvasRect, maximum: model.maximumCanvasSide,
                         pointsPerPixel: viewport.scale)
            canvasDrag = drag
        }
        model.setCanvasRect(drag.rect(after: translation, keepsRatio: NSEvent.modifierFlags.contains(.shift)))
    }

    private func endResizingCanvas() {
        canvasDrag = nil
        model.endCanvasAdjustment()
    }

    /// The canvas's size while it is dragged, above its top left corner and always in view.
    private func sizeBadge(above canvas: CGRect, in size: CGSize) -> some View {
        let output = model.canvasRect.size
        return pill("\(Int(output.width)) × \(Int(output.height))")
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .offset(x: min(max(canvas.minX, 0), max(size.width - 100, 0)),
                    y: min(max(canvas.minY - 28, 4), max(size.height - 26, 0)))
            .allowsHitTesting(false)
            .accessibilityIdentifier("screenshot.stitch.canvas.size")
    }

    /// The rendered preview over the canvas; while the canvas is resized it also shows what lies outside.
    @ViewBuilder
    private func image(_ preview: ScreenshotStitchModel.Preview, in shown: CGRect, canvas: CGRect) -> some View {
        let isTransparent = model.settings.backgroundIsTransparent
        if isTransparent {
            ScreenshotTransparencyGrid()
                .frame(width: canvas.width, height: canvas.height)
                .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
                .position(x: canvas.midX, y: canvas.midY)
        }
        Image(decorative: preview.image, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: shown.width, height: shown.height)
            .overlay {
                if !model.marks.isEmpty {
                    ScreenshotStitchMarksPreview(preview: preview, marks: model.markup.canvasModel(for: preview))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay { if canvasDrag == nil { Rectangle().strokeBorder(ScreenshotControls.ink.opacity(0.15)) } }
            .shadow(color: .black.opacity(isTransparent ? 0 : 0.22), radius: 9, y: 6)
            .onTapGesture { model.selection = nil }
            .accessibilityIdentifier("screenshot.stitch.previewImage")
            .position(x: shown.midX, y: shown.midY)
    }

    @ViewBuilder
    private func itemArea(id: UUID, index: Int, frame: CGRect, scale: CGFloat) -> some View {
        let isSelected = model.selection == id
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .overlay(Rectangle().strokeBorder(isSelected ? TFColors.accent : .clear, lineWidth: 2))
            .frame(width: max(frame.width, 1), height: max(frame.height, 1))
            // Every gesture and hover below goes before `position`: attached after it, SwiftUI stretches its hit
            // area over the whole canvas, so one image takes the clicks meant for the others.
            .onTapGesture { model.selection = isSelected ? nil : id }
            .gesture(placementGesture(id: id, kind: .move, scale: scale))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("screenshot.stitch.placement.\(index)")
            .position(x: frame.midX, y: frame.midY)
        if isSelected {
            edgeHandle(id: id, frame: frame, top: true)
            edgeHandle(id: id, frame: frame, top: false)
            resizeHandle(id: id, frame: frame, scale: scale)
        }
    }

    private func placementGesture(id: UUID, kind: PlacementDrag.Kind, scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: kind == .move ? 3 : 1, coordinateSpace: .global)
            .onChanged { value in
                let drag = placementDrag ?? beginPlacementDrag(id: id, kind: kind, scale: scale)
                model.selection = id
                let requested = drag.frame(after: value.translation)
                let applied = model.setManualFrame(id, frame: requested) ?? requested
                var updated = drag
                updated.currentFrame = applied
                placementDrag = updated
            }
            .onEnded { _ in placementDrag = nil; model.endCoalescingChanges() }
    }

    private func beginPlacementDrag(id: UUID, kind: PlacementDrag.Kind, scale: CGFloat) -> PlacementDrag {
        let start = model.unreducedFrame(for: id) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return PlacementDrag(id: id, kind: kind, startFrame: start, currentFrame: start,
                             pointsPerPixel: max(scale, 0.0001))
    }

    /// The selected image's bottom-right corner; dragging scales it from its top-left corner.
    private func resizeHandle(id: UUID, frame: CGRect, scale: CGFloat) -> some View {
        let isActive = placementDrag?.id == id && placementDrag?.kind == .resize
        return Circle()
            .fill(isActive ? TFColors.accent : Color.white)
            .overlay(Circle().strokeBorder(isActive ? Color.white : TFColors.accent, lineWidth: 1.5))
            .frame(width: 13, height: 13)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .gesture(placementGesture(id: id, kind: .resize, scale: scale))
            .accessibilityLabel(L("screenshot.stitch.resize"))
            .accessibilityIdentifier("screenshot.stitch.resize")
            .position(x: frame.maxX, y: frame.maxY)
    }

    /// A bar on the selected image's edge; dragging it cuts rows off that side. Hovering names it, and while it
    /// is dragged a label beside it shows how many rows that side has lost.
    private func edgeHandle(id: UUID, frame: CGRect, top: Bool) -> some View {
        let edge = Edge(id: id, top: top)
        let isActive = trimDrag?.id == id && draggedTop == top
        return Capsule()
            .fill(isActive || hoveredEdge == edge ? TFColors.accent : Color.white)
            .overlay(Capsule().strokeBorder(isActive || hoveredEdge == edge ? Color.white : TFColors.accent,
                                            lineWidth: 1.5))
            .frame(width: min(35, max(frame.width - 8, 12)), height: 9)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .frame(width: 64, height: 20)
            .contentShape(Rectangle())
            .overlay(alignment: .leading) {
                // Right of the handle, level with the edge, so it never leaves the preview at the top or bottom.
                if isActive || hoveredEdge == edge {
                    edgeLabel(id: id, top: top, isDragging: isActive)
                        .fixedSize()
                        .offset(x: 60)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            // Measured on screen: the handle moves with the cut while it is dragged.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                let drag = trimDrag ?? Self.startTrim(id: id, height: frame.height, in: model)
                if trimDrag == nil { model.endCoalescingChanges() }
                trimDrag = drag
                draggedTop = top
                let trims = drag.trims(after: value.translation.height, top: top)
                model.setTrim(id, top: trims.top, bottom: trims.bottom)
            }.onEnded { _ in trimDrag = nil; model.endCoalescingChanges() })
            .onHover { inside in
                if inside {
                    if hoveredEdge == nil { NSCursor.resizeUpDown.push() } else { NSCursor.resizeUpDown.set() }
                    hoveredEdge = edge
                } else if hoveredEdge == edge {
                    hoveredEdge = nil
                    NSCursor.pop()
                }
            }
            .onDisappear {
                // Deselected under the pointer: no exit event comes, so give the cursor back here.
                if hoveredEdge == edge { hoveredEdge = nil; NSCursor.pop() }
            }
            .accessibilityLabel(L(top ? "screenshot.stitch.trimTop" : "screenshot.stitch.trimBottom"))
            .accessibilityIdentifier(top ? "screenshot.stitch.trimTop" : "screenshot.stitch.trimBottom")
            .position(x: frame.midX, y: top ? frame.minY : frame.maxY)
    }

    private func edgeLabel(id: UUID, top: Bool, isDragging: Bool) -> some View {
        pill(isDragging ? L("screenshot.stitch.trimmed", Self.cutRows(id: id, top: top, in: model))
                        : L(top ? "screenshot.stitch.trimTop" : "screenshot.stitch.trimBottom"))
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(.black.opacity(0.75)))
    }

    /// The rows cut from one side of an image, by hand or where it repeats its neighbour.
    static func cutRows(id: UUID, top: Bool, in model: ScreenshotStitchModel) -> Int {
        guard let index = model.items.firstIndex(where: { $0.id == id }) else { return 0 }
        let trim = model.trims()[index]
        return top ? trim.top : trim.bottom
    }

    /// The cuts in effect when the drag begins (by hand or from an overlap) become the hand-made ones.
    /// `height` is the image's height in the preview, in points.
    static func startTrim(id: UUID, height: CGFloat, in model: ScreenshotStitchModel) -> TrimDrag {
        guard let index = model.items.firstIndex(where: { $0.id == id }) else {
            return TrimDrag(id: id, top: 0, bottom: 0, pointsPerRow: 1)
        }
        let trim = model.trims()[index]
        let rows = max(model.items[index].image.height - trim.top - trim.bottom, 1)
        return TrimDrag(id: id, top: trim.top, bottom: trim.bottom, pointsPerRow: height / CGFloat(rows))
    }
}

extension ScreenshotStitchPreview {
    /// The canvas's size, or the selected image and what was done to it; then a notice when the canvas cuts images
    /// off or the result was scaled down, and the zoom.
    private func info(in size: CGSize) -> some View {
        HStack(spacing: 8) {
            if let notice = model.historyNotice {
                Text(notice).foregroundStyle(TFColors.textTertiary)
            } else if let selected = model.selection, let index = model.items.firstIndex(where: { $0.id == selected }) {
                ScreenshotStitchSelectionInfo(model: model, item: model.items[index], number: index + 1)
            } else if !model.isEmpty {
                ScreenshotStitchCanvasFields(model: model, focus: focus)
            }
            Spacer(minLength: 0)
            if let preview = model.preview, !model.isEmpty {
                if let notice = Self.notice(cutsImages: preview.cutsImages, isReduced: preview.isReduced) {
                    Text(notice)
                        .foregroundStyle(TFColors.warning)
                        .help(notice)
                        .accessibilityIdentifier(preview.cutsImages ? "screenshot.stitch.canvas.cut"
                                                     : "screenshot.stitch.reduced")
                }
                Text(Self.zoomText(
                    outputSize: preview.outputSize,
                    previewWidth: preview.canvasRect.width * viewport(of: preview, in: size).scale
                ))
                .monospacedDigit()
                .foregroundStyle(TFColors.textTertiary)
                .fixedSize()
                .accessibilityIdentifier("screenshot.stitch.info")
            }
        }
        .font(.system(size: 11.5))
        .lineLimit(1)
    }

    static func notice(cutsImages: Bool, isReduced: Bool) -> String? {
        if cutsImages { return L("screenshot.stitch.canvas.cut") }
        return isReduced ? L("screenshot.stitch.reduced", Int(ScreenshotStitchLayout.maxDimension)) : nil
    }

    static func zoomText(outputSize: CGSize, previewWidth: CGFloat) -> String {
        let zoom = outputSize.width > 0 ? previewWidth / outputSize.width : 1
        return "\(Int((zoom * 100).rounded()))%"
    }

    /// `size` scaled to fit in `bounds`, never enlarged, centered.
    static func fit(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }

    /// A frame in preview pixels, in view points.
    static func map(_ frame: CGRect, factor: CGFloat, in fitted: CGRect) -> CGRect {
        CGRect(x: fitted.minX + frame.minX * factor, y: fitted.minY + frame.minY * factor,
               width: frame.width * factor, height: frame.height * factor)
    }

    /// A frame in unreduced output pixels, in view points; `origin` is at the top left of `fitted`.
    static func mapPlacement(_ frame: CGRect, in fitted: CGRect, outputSize: CGSize,
                             origin: CGPoint = .zero) -> CGRect {
        guard fitted.width > 0, outputSize.width > 0 else { return .zero }
        let scale = fitted.width / outputSize.width
        return CGRect(x: fitted.minX + (frame.minX - origin.x) * scale,
                      y: fitted.minY + (frame.minY - origin.y) * scale,
                      width: frame.width * scale, height: frame.height * scale)
    }
}
