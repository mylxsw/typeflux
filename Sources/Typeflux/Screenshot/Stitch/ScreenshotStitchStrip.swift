import SwiftUI

/// The images being joined, in order: click one to select it, drag to reorder, ✕ on hover to take it out.
struct ScreenshotStitchStrip: View {
    @ObservedObject var model: ScreenshotStitchModel
    let metrics: ScreenshotStitchMetrics
    let add: () -> Void

    @State private var hovered: UUID?
    @State private var dragged: (id: UUID, offset: CGFloat)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) { rows }
            TFButton(title: L("screenshot.stitch.add"), systemImage: "plus", fillsWidth: true, action: add)
                .disabled(model.remainingCapacity == 0)
                .padding(.horizontal, metrics.isNarrow ? 8 : 14)
                .padding(.top, 8)
                .padding(.bottom, 14)
                .accessibilityIdentifier("screenshot.stitch.add")
        }
    }

    private var rows: some View {
        let heights = model.items.map(rowHeight)
        let from = dragged.flatMap { drag in model.items.firstIndex { $0.id == drag.id } }
        let target = from.map { Self.target(from: $0, offset: dragged?.offset ?? 0, heights: heights) }
        return VStack(spacing: ScreenshotStitchMetrics.rowSpacing) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                let isDragged = index == from
                row(item, index: index, isDragged: isDragged)
                    .offset(y: isDragged ? dragged?.offset ?? 0
                        : Self.shift(of: index, from: from, to: target, heights: heights))
                    .zIndex(isDragged ? 1 : 0)
                    .animation(isDragged || dragged == nil || reduceMotion ? nil : .easeOut(duration: 0.14),
                               value: target)
            }
            ForEach(0 ..< model.pendingCount, id: \.self) { _ in
                ScreenshotStitchThumbnail(image: nil, size: CGSize(width: metrics.thumbnailWidth, height: 80),
                                          isSelected: false, isHovered: false) {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .padding(ScreenshotStitchMetrics.columnPadding)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screenshot.stitch.thumbnails")
    }

    private func thumbnailSize(_ item: ScreenshotStitchModel.Item) -> CGSize {
        CGSize(width: metrics.thumbnailWidth, height: metrics.thumbnailHeight(
            for: CGSize(width: item.image.width, height: item.image.height)))
    }

    private func rowHeight(_ item: ScreenshotStitchModel.Item) -> CGFloat {
        thumbnailSize(item).height + ScreenshotStitchMetrics.rowPadding * 2
    }

    private func row(_ item: ScreenshotStitchModel.Item, index: Int, isDragged: Bool) -> some View {
        let isSelected = model.selection == item.id
        return ScreenshotStitchThumbnail(image: item.thumbnail, size: thumbnailSize(item), isSelected: isSelected,
                                         isHovered: hovered == item.id) {
            ClipboardStitchBadge(order: index + 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if hovered == item.id, dragged == nil {
                removeButton(item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .background {
            if isDragged {
                RoundedRectangle(cornerRadius: TFMetrics.itemCornerRadius, style: .continuous)
                    .fill(AskTheme.popoverSurface)
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 8)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
        .onTapGesture { select(item.id) }
        .accessibilityAction { select(item.id) }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global).onChanged { value in
            dragged = (item.id, value.translation.height)
        }.onEnded { value in
            dragged = nil
            model.move(from: index, to: Self.target(from: index, offset: value.translation.height,
                                                    heights: model.items.map(rowHeight)))
        })
        .help(item.url?.lastPathComponent ?? "")
        .accessibilityLabel(L("screenshot.stitch.nth", index + 1))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("screenshot.stitch.item.\(index)")
    }

    private func select(_ id: UUID) {
        if model.markup.isAnnotating {
            model.selection = id
            model.markup.locateImage(id)
        } else {
            model.selection = model.selection == id ? nil : id
        }
    }

    private func removeButton(_ item: ScreenshotStitchModel.Item) -> some View {
        Button { model.remove(item.id) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(.black.opacity(0.72)))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("screenshot.stitch.remove"))
        .accessibilityLabel(L("screenshot.stitch.remove"))
    }

    // MARK: Reordering

    /// Where a row dragged by `offset` points lands: after every other row whose middle its own middle has passed.
    static func target(from index: Int, offset: CGFloat, heights: [CGFloat]) -> Int {
        guard heights.indices.contains(index) else { return index }
        var middles: [CGFloat] = [], top: CGFloat = 0
        for height in heights {
            middles.append(top + height / 2)
            top += height + ScreenshotStitchMetrics.rowSpacing
        }
        let middle = middles[index] + offset
        return middles.indices.filter { $0 != index && middles[$0] < middle }.count
    }

    /// How far a row moves aside while the one at `from` would land at `to`.
    static func shift(of index: Int, from: Int?, to: Int?, heights: [CGFloat]) -> CGFloat {
        guard let from, let to, index != from, heights.indices.contains(from) else { return 0 }
        let step = heights[from] + ScreenshotStitchMetrics.rowSpacing
        if index > from, index <= to { return -step }
        if index < from, index >= to { return step }
        return 0
    }
}
