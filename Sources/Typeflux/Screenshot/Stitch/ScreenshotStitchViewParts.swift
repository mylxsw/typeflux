import SwiftUI

/// The joined image as it will be copied, with the selected image outlined and its top and bottom edges
/// draggable to cut rows off it.
struct ScreenshotStitchPreview: View {
    @ObservedObject var model: ScreenshotStitchModel
    let textColor: Color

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

    @State private var trimDrag: TrimDrag?
    @State private var placementDrag: PlacementDrag?
    @State private var draggedTop = true
    @State private var hoveredEdge: Edge?

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                ZStack {
                    if let preview = model.preview, !model.isEmpty {
                        let size = CGSize(width: preview.image.width, height: preview.image.height)
                        let fitted = Self.fit(size, in: CGRect(origin: .zero, size: geometry.size))
                        let factor = fitted.width / max(size.width, 1)
                        image(preview, in: fitted)
                        ForEach(Array(preview.ids.enumerated()), id: \.element) { index, id in
                            if index < preview.frames.count {
                                let base = Self.map(preview.frames[index], factor: factor, in: fitted)
                                let frame = placementDrag?.id == id
                                    ? Self.mapPlacement(placementDrag!.currentFrame, in: fitted,
                                                        outputSize: preview.unreducedOutputSize)
                                    : base
                                itemArea(id: id, index: index, frame: frame, fitted: fitted,
                                         outputSize: preview.unreducedOutputSize)
                            }
                        }
                    } else if model.isEmpty, model.pendingCount == 0 {
                        emptyState
                    }
                    if model.pendingCount > 0 || (model.preview == nil && !model.isEmpty) || model.isExporting {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            info
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("screenshot.stitch.preview"))
    }

    private func image(_ preview: ScreenshotStitchModel.Preview, in fitted: CGRect) -> some View {
        Image(decorative: preview.image, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: fitted.width, height: fitted.height)
            .background {
                if model.settings.backgroundIsTransparent {
                    ScreenshotTransparencyGrid()
                }
            }
            .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
            .position(x: fitted.midX, y: fitted.midY)
            .onTapGesture { model.selection = nil }
            .accessibilityIdentifier("screenshot.stitch.previewImage")
    }

    @ViewBuilder
    private func itemArea(id: UUID, index: Int, frame: CGRect, fitted: CGRect, outputSize: CGSize) -> some View {
        let isSelected = model.selection == id
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .overlay(Rectangle().strokeBorder(isSelected ? AskTheme.accent : .clear, lineWidth: 2))
            .frame(width: max(frame.width, 1), height: max(frame.height, 1))
            .position(x: frame.midX, y: frame.midY)
            .onTapGesture { model.selection = isSelected ? nil : id }
            .gesture(placementGesture(id: id, kind: .move, fitted: fitted, outputSize: outputSize))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("screenshot.stitch.placement.\(index)")
        if isSelected {
            edgeHandle(id: id, frame: frame, top: true)
            edgeHandle(id: id, frame: frame, top: false)
            resizeHandle(id: id, frame: frame, fitted: fitted, outputSize: outputSize)
        }
    }

    private func placementGesture(id: UUID, kind: PlacementDrag.Kind, fitted: CGRect,
                                  outputSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: kind == .move ? 3 : 1, coordinateSpace: .global)
            .onChanged { value in
                let drag = placementDrag ?? beginPlacementDrag(
                    id: id, kind: kind, fitted: fitted, outputSize: outputSize
                )
                model.selection = id
                let requested = drag.frame(after: value.translation)
                let applied = model.setManualFrame(id, frame: requested) ?? requested
                var updated = drag
                updated.currentFrame = applied
                placementDrag = updated
            }
            .onEnded { _ in placementDrag = nil }
    }

    private func beginPlacementDrag(id: UUID, kind: PlacementDrag.Kind, fitted: CGRect,
                                    outputSize: CGSize) -> PlacementDrag {
        let start = model.unreducedFrame(for: id) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let scale = fitted.width / max(outputSize.width, 1)
        return PlacementDrag(id: id, kind: kind, startFrame: start, currentFrame: start,
                             pointsPerPixel: max(scale, 0.0001))
    }

    /// The selected image's bottom-right corner; dragging scales it from its top-left corner.
    private func resizeHandle(id: UUID, frame: CGRect, fitted: CGRect, outputSize: CGSize) -> some View {
        let isActive = placementDrag?.id == id && placementDrag?.kind == .resize
        return Circle()
            .fill(isActive ? AskTheme.accent : Color.white)
            .overlay(Circle().strokeBorder(isActive ? Color.white : AskTheme.accent, lineWidth: 1.5))
            .frame(width: 12, height: 12)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .position(x: frame.maxX, y: frame.maxY)
            .gesture(placementGesture(id: id, kind: .resize, fitted: fitted, outputSize: outputSize))
            .accessibilityLabel(L("screenshot.stitch.resize"))
            .accessibilityIdentifier("screenshot.stitch.resize")
    }

    /// A bar on the selected image's edge; dragging it cuts rows off that side. Hovering names it, and while it
    /// is dragged a label beside it shows how many rows that side has lost.
    private func edgeHandle(id: UUID, frame: CGRect, top: Bool) -> some View {
        let edge = Edge(id: id, top: top)
        let isActive = trimDrag?.id == id && draggedTop == top
        return Capsule()
            .fill(isActive || hoveredEdge == edge ? AskTheme.accent : Color.white)
            .overlay(Capsule().strokeBorder(isActive || hoveredEdge == edge ? Color.white : AskTheme.accent,
                                            lineWidth: 1.5))
            .frame(width: min(44, max(frame.width - 8, 12)), height: 8)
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
            .position(x: frame.midX, y: top ? frame.minY : frame.maxY)
            // Measured on screen: the handle moves with the cut while it is dragged.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                let drag = trimDrag ?? Self.startTrim(id: id, height: frame.height, in: model)
                trimDrag = drag
                draggedTop = top
                let trims = drag.trims(after: value.translation.height, top: top)
                model.setTrim(id, top: trims.top, bottom: trims.bottom)
            }.onEnded { _ in trimDrag = nil })
            .onHover { inside in
                hoveredEdge = inside ? edge : (hoveredEdge == edge ? nil : hoveredEdge)
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .onDisappear {
                // Deselected under the pointer: no exit event comes, so give the cursor back here.
                if hoveredEdge == edge { hoveredEdge = nil; NSCursor.pop() }
            }
            .accessibilityLabel(L(top ? "screenshot.stitch.trimTop" : "screenshot.stitch.trimBottom"))
            .accessibilityIdentifier(top ? "screenshot.stitch.trimTop" : "screenshot.stitch.trimBottom")
    }

    private func edgeLabel(id: UUID, top: Bool, isDragging: Bool) -> some View {
        Text(isDragging ? L("screenshot.stitch.trimmed", Self.cutRows(id: id, top: top, in: model))
                        : L(top ? "screenshot.stitch.trimTop" : "screenshot.stitch.trimBottom"))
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

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(textColor.opacity(0.35))
            Text(L("screenshot.stitch.empty"))
                .font(.system(size: 12)).foregroundStyle(textColor.opacity(0.55))
        }
        .frame(maxWidth: 360, maxHeight: 200)
        .background(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(textColor.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .accessibilityIdentifier("screenshot.stitch.empty")
    }

    /// "2340 × 5064 px · 46%", and a notice when the result was scaled down.
    private var info: some View {
        HStack(spacing: 8) {
            if let preview = model.preview, !model.isEmpty {
                Text(Self.infoText(outputSize: preview.outputSize, previewWidth: CGFloat(preview.image.width)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(textColor.opacity(0.55))
                    .accessibilityIdentifier("screenshot.stitch.info")
                if preview.isReduced {
                    Label(L("screenshot.stitch.reduced", Int(ScreenshotStitchLayout.maxDimension)),
                          systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
        }
        .frame(height: 16)
    }

    static func infoText(outputSize: CGSize, previewWidth: CGFloat) -> String {
        let zoom = outputSize.width > 0 ? previewWidth / outputSize.width : 1
        return "\(Int(outputSize.width)) × \(Int(outputSize.height)) px · \(Int((zoom * 100).rounded()))%"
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

    /// A manual frame in unreduced output pixels, in view points.
    static func mapPlacement(_ frame: CGRect, in fitted: CGRect, outputSize: CGSize) -> CGRect {
        guard fitted.width > 0, outputSize.width > 0 else { return .zero }
        let scale = fitted.width / outputSize.width
        return CGRect(x: fitted.minX + frame.minX * scale, y: fitted.minY + frame.minY * scale,
                      width: frame.width * scale, height: frame.height * scale)
    }
}

/// The images in order: numbered thumbnails in rows that drag to reorder, with ✕ on hover, and `trailing`
/// (the "+" button) in the last cell.
struct ScreenshotStitchThumbnailGrid<Trailing: View>: View {
    @ObservedObject var model: ScreenshotStitchModel
    let textColor: Color
    @ViewBuilder let trailing: () -> Trailing

    @State private var hovered: UUID?
    @State private var dragged: (id: UUID, offset: CGSize)?

    private static var side: CGFloat { ScreenshotStitchView.thumbnailSide }
    private static var spacing: CGFloat { ScreenshotStitchView.thumbnailSpacing }
    private static var columns: Int { ScreenshotStitchView.thumbnailColumns }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.side), spacing: Self.spacing), count: Self.columns),
                  alignment: .leading, spacing: Self.spacing) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                thumbnail(item, index: index)
            }
            ForEach(0 ..< model.pendingCount, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 8).fill(textColor.opacity(0.08))
                    .frame(width: Self.side, height: Self.side)
                    .overlay(ProgressView().controlSize(.small))
            }
            trailing()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screenshot.stitch.thumbnails")
    }

    private func thumbnail(_ item: ScreenshotStitchModel.Item, index: Int) -> some View {
        let isSelected = model.selection == item.id
        let offset = dragged?.id == item.id ? dragged?.offset ?? .zero : .zero
        return Image(decorative: item.thumbnail, scale: 1)
            .resizable()
            .scaledToFill()
            .frame(width: Self.side, height: Self.side)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? AskTheme.accent : .white.opacity(0.15), lineWidth: isSelected ? 2 : 1))
            .overlay(alignment: .topLeading) {
                Text("\(index + 1)")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(Circle().fill(AskTheme.accent))
                    .padding(3)
            }
            .overlay(alignment: .topTrailing) {
                if hovered == item.id, dragged == nil {
                    Button { model.remove(item.id) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(.black.opacity(0.7)))
                    }
                    .buttonStyle(.plain)
                    .padding(3)
                    .accessibilityLabel(L("screenshot.stitch.remove"))
                }
            }
            .offset(offset)
            .zIndex(offset == .zero ? 0 : 1)
            .shadow(color: .black.opacity(offset == .zero ? 0 : 0.35), radius: 6, y: 3)
            .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
            .onTapGesture { model.selection = isSelected ? nil : item.id }
            .gesture(DragGesture(minimumDistance: 4).onChanged { value in
                dragged = (item.id, value.translation)
            }.onEnded { value in
                dragged = nil
                model.move(from: index, to: ScreenshotStitchView.thumbnailTarget(
                    from: index, translation: value.translation, columns: Self.columns, count: model.items.count
                ))
            })
            .help(item.url?.lastPathComponent ?? "")
            .accessibilityLabel("\(index + 1)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("screenshot.stitch.item.\(index)")
    }
}

extension ScreenshotStitchView {
    /// Where a thumbnail dragged by `translation` points lands in a grid `columns` wide.
    static func thumbnailTarget(from index: Int, translation: CGSize, columns: Int, count: Int) -> Int {
        let pitch = thumbnailSide + thumbnailSpacing
        let columns = max(columns, 1)
        let column = min(max(index % columns + Int((translation.width / pitch).rounded()), 0), columns - 1)
        let row = max(index / columns + Int((translation.height / pitch).rounded()), 0)
        return min(row * columns + column, max(count - 1, 0))
    }
}

/// The "+" menu: copied images to add or take out, a new capture, and files.
struct ScreenshotStitchAddMenu: View {
    @ObservedObject var model: ScreenshotStitchModel
    let urls: [URL]
    let perform: (ScreenshotStitchView.Action) -> Void

    @State private var thumbnails: [URL: CGImage] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScreenshotControls.caption(L("screenshot.stitch.add.clipboard"))
                .padding(.horizontal, 8)
            if urls.isEmpty {
                Text(L("screenshot.stitch.add.noClipboard"))
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(60), spacing: 6), count: 4), spacing: 6) {
                    ForEach(urls, id: \.self) { url in clipboardImage(url) }
                }
                .padding(.horizontal, 6)
            }
            Rectangle().fill(AskTheme.border).frame(height: 1)
            ScreenshotControls.menuRow("camera.viewfinder", L("screenshot.stitch.add.capture"), shortcut: "⌘N") {
                perform(.capture)
            }
            .accessibilityIdentifier("screenshot.stitch.add.capture")
            ScreenshotControls.menuRow("folder", L("screenshot.stitch.add.file"), shortcut: "⌘O") {
                perform(.addFiles)
            }
            .accessibilityIdentifier("screenshot.stitch.add.file")
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .frame(width: 280)
        .task(id: urls) {
            let urls = urls
            thumbnails = await Task.detached(priority: .userInitiated) {
                Dictionary(urls.compactMap { url in
                    ScreenshotImageLoader.thumbnail(url, filling: 128).map { (url, $0) }
                }, uniquingKeysWith: { first, _ in first })
            }.value
        }
    }

    private func clipboardImage(_ url: URL) -> some View {
        let isAdded = model.contains(url)
        return Button { perform(.toggleClipboardImage(url)) } label: {
            ZStack {
                if let image = thumbnails[url] {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Color.primary.opacity(0.06)
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(isAdded ? AskTheme.accent : Color.primary.opacity(0.12), lineWidth: isAdded ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                if isAdded {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white, AskTheme.accent)
                        .padding(3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(url.lastPathComponent)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityAddTraits(isAdded ? .isSelected : [])
    }
}
