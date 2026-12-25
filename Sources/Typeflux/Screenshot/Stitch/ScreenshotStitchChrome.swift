import SwiftUI

/// The stitch window's measurements at one window width. A narrow window gets narrower columns.
struct ScreenshotStitchMetrics: Equatable {
    static let headerHeight: CGFloat = 46
    /// Clear of the window buttons, which are wider apart from macOS 26 on.
    static let titleInset: CGFloat = 86
    static let footerHeight: CGFloat = 60
    static let infoHeight: CGFloat = 44
    static let narrowWidth: CGFloat = 980
    /// Around a thumbnail in its row, and the row in the column.
    static let rowPadding: CGFloat = 6
    static let columnPadding: CGFloat = 8
    static let rowSpacing: CGFloat = 2
    static let inspectorPadding: CGFloat = 16

    var isNarrow: Bool

    init(windowWidth: CGFloat) {
        isNarrow = windowWidth < Self.narrowWidth
    }

    var sidebarWidth: CGFloat { isNarrow ? 132 : 168 }
    var inspectorWidth: CGFloat { isNarrow ? 228 : 240 }
    var inspectorContentWidth: CGFloat { inspectorWidth - Self.inspectorPadding * 2 }
    var thumbnailWidth: CGFloat { sidebarWidth - (Self.rowPadding + Self.columnPadding) * 2 }

    /// As tall as the image at the row's width, within limits; a longer image shows its top.
    func thumbnailHeight(for size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 50 }
        return min(max((thumbnailWidth * size.height / size.width).rounded(), 50), 116)
    }
}

/// The skeleton both stages share: images on the left, a large picture in the middle, options on the right and the
/// actions below. Everything lies on the window's one material, parted by hairlines.
struct ScreenshotStitchSkeleton<Sidebar: View, Center: View, Inspector: View, Footer: View>: View {
    let metrics: ScreenshotStitchMetrics
    var showsSidebar = true
    var showsInspector = true
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let center: () -> Center
    @ViewBuilder let inspector: () -> Inspector
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showsSidebar {
                    sidebar()
                        .frame(width: metrics.sidebarWidth)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(alignment: .trailing) { ScreenshotStitchSeparator(axis: .vertical) }
                }
                center()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showsInspector {
                    inspector()
                        .frame(width: metrics.inspectorWidth)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(alignment: .leading) { ScreenshotStitchSeparator(axis: .vertical) }
                }
            }
            HStack(spacing: TFMetrics.toolbarSpacing) { footer() }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .frame(height: ScreenshotStitchMetrics.footerHeight)
                .overlay(alignment: .top) { ScreenshotStitchSeparator() }
        }
    }
}

/// A hairline between parts of the window.
struct ScreenshotStitchSeparator: View {
    var axis: Axis = .horizontal
    @Environment(\.interfaceStyle) private var style
    @Environment(\.colorScheme) private var colorScheme

    /// Classic's own divider is black, which does not show on the dark window.
    static func color(style: InterfaceStyle, dark: Bool) -> Color {
        guard !style.usesGlass else { return AskTheme.separator }
        return dark ? AskClassic.cardBorder : AskClassic.divider
    }

    var body: some View {
        Rectangle()
            .fill(Self.color(style: style, dark: colorScheme == .dark))
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A thumbnail in the left column, cut to its top, with the order it is joined in.
struct ScreenshotStitchThumbnail<Overlay: View>: View {
    static var radius: CGFloat { 6 }

    let image: CGImage?
    let size: CGSize
    let isSelected: Bool
    let isHovered: Bool
    var caption: String?
    @ViewBuilder let overlay: () -> Overlay

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .top) {
                TFColors.control
                if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill() }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
            .overlay(shape.strokeBorder(ScreenshotControls.ink.opacity(0.15)))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: Self.radius + 2, style: .continuous)
                        .strokeBorder(TFColors.accent, lineWidth: 2)
                        .padding(-2)
                }
            }
            .overlay(content: overlay)
            if let caption {
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? TFColors.textPrimary : TFColors.textTertiary)
                    .lineLimit(1)
                    .frame(width: size.width, height: 14, alignment: .leading)
            }
        }
        .padding(ScreenshotStitchMetrics.rowPadding)
        .background(
            isSelected ? AskTheme.accentSoft : isHovered ? TFColors.hoverOverlay : .clear,
            in: RoundedRectangle(cornerRadius: TFMetrics.itemCornerRadius, style: .continuous)
        )
    }
}

/// The dashed box where images can be dropped, with buttons that add them another way.
struct ScreenshotStitchEmptyState<Buttons: View>: View {
    var title: String?
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo")
                .font(.system(size: 26, weight: .light))
                .accessibilityHidden(true)
            if let title {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(TFColors.textPrimary)
            }
            Text(L("screenshot.stitch.empty")).font(.system(size: 13))
                .accessibilityIdentifier("screenshot.stitch.empty")
            HStack(spacing: TFMetrics.toolbarSpacing, content: buttons).padding(.top, 10)
        }
        .foregroundStyle(TFColors.textTertiary)
        .frame(maxWidth: 440, maxHeight: 220)
        .background(RoundedRectangle(cornerRadius: TFMetrics.cardCornerRadius, style: .continuous)
            .strokeBorder(ScreenshotControls.ink.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .padding(12)
    }
}

extension View {
    /// Buttons that exist only for their keys.
    func screenshotHiddenShortcuts() -> some View {
        buttonStyle(.plain)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}
