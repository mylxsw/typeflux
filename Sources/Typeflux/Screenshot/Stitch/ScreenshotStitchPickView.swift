import SwiftUI

/// Choosing images in the stitch window: thumbnails on the left, the highlighted one large in the middle.
/// Click to look; click its circle, double-click or press Return to pick. The numbers are the order they are joined in.
struct ScreenshotStitchPickView: View {
    @ObservedObject var picker: ScreenshotStitchPicker
    let metrics: ScreenshotStitchMetrics
    let perform: (ScreenshotStitchView.Action) -> Void

    @State private var hovered: String?

    private var isEmpty: Bool { picker.rows.isEmpty && !picker.isLoading }

    var body: some View {
        ScreenshotStitchSkeleton(metrics: metrics, showsSidebar: !isEmpty, showsInspector: false) {
            list
        } center: {
            VStack(spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let current = picker.current {
                    info(current)
                        .padding(.horizontal, 16)
                        .frame(height: ScreenshotStitchMetrics.infoHeight)
                }
            }
        } inspector: {
            EmptyView()
        } footer: {
            actions
        }
        .background(shortcuts)
    }

    // MARK: List

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: ScreenshotStitchMetrics.rowSpacing) {
                    ForEach(picker.rows) { row in
                        if let header = row.header {
                            Text(header)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(TFColors.textTertiary)
                                .padding(.horizontal, ScreenshotStitchMetrics.rowPadding)
                                .padding(.top, row.id == picker.rows.first?.id ? 0 : 8)
                                .padding(.bottom, 4)
                        }
                        self.row(row.candidate).id(row.id)
                    }
                }
                .padding(ScreenshotStitchMetrics.columnPadding)
            }
            .onChange(of: picker.highlighted) { id in
                // Without an anchor the list scrolls only when the row is not in view.
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func row(_ candidate: ScreenshotStitchPicker.Candidate) -> some View {
        ScreenshotStitchPickRow(picker: picker, candidate: candidate, metrics: metrics,
                                isSelected: picker.highlighted == candidate.id, isHovered: hovered == candidate.id)
            .overlay(ClipboardRowClickArea(
                onClick: { clicks in if clicks == 2 { perform(.togglePick(candidate.id)) } },
                onPress: { picker.highlight(candidate.id) },
                onCommandClick: { perform(.togglePick(candidate.id)) }
            ))
            .accessibilityElement(children: .combine)
            .accessibilityAction { picker.highlight(candidate.id) }
            .accessibilityAddTraits(picker.highlighted == candidate.id ? .isSelected : [])
            .accessibilityIdentifier("screenshot.stitch.candidate")
            .overlay(alignment: .topLeading) { circle(candidate) }
            .onHover { hovered = $0 ? candidate.id : (hovered == candidate.id ? nil : hovered) }
    }

    /// The order an image is joined in, or an empty circle; clicking it picks the image or takes it out.
    private func circle(_ candidate: ScreenshotStitchPicker.Candidate) -> some View {
        let order = picker.order(of: candidate.id)
        return Button {
            picker.highlight(candidate.id)
            perform(.togglePick(candidate.id))
        } label: {
            Group {
                if order != nil {
                    ClipboardStitchBadge(order: order)
                } else {
                    Circle().fill(.black.opacity(0.38))
                        .overlay(Circle().strokeBorder(.white.opacity(0.92), lineWidth: 1.5))
                        .frame(width: 20, height: 20)
                        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                        .padding(6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(ScreenshotStitchMetrics.rowPadding)
        .help(L(order == nil ? "screenshot.stitch.pick" : "screenshot.stitch.remove"))
        .accessibilityLabel(L(order == nil ? "screenshot.stitch.pick" : "screenshot.stitch.remove"))
        .accessibilityValue(order.map { L("clipboard.stitch.order", $0) } ?? "")
        .accessibilityIdentifier("screenshot.stitch.candidate.toggle")
    }

    // MARK: Large image

    @ViewBuilder
    private var content: some View {
        if let current = picker.current {
            ScreenshotStitchLargeImage(picker: picker, candidate: current)
                .padding(EdgeInsets(top: 16, leading: 16, bottom: 4, trailing: 16))
                .accessibilityIdentifier("screenshot.stitch.large")
        } else if isEmpty {
            ScreenshotStitchEmptyState(title: L("screenshot.stitch.add.noClipboard")) { sources }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func info(_ current: ScreenshotStitchPicker.Candidate) -> some View {
        let isPicked = picker.order(of: current.id) != nil
        return HStack(spacing: 8) {
            Text(ScreenshotStitchPicker.sourceName(of: current) ?? current.entry.title)
                .font(.system(size: 12, weight: .medium))
            Text(ScreenshotStitchPicker.summary(of: current))
                .font(.system(size: 11.5)).foregroundStyle(TFColors.textTertiary)
                .layoutPriority(1)
            Spacer(minLength: 0)
            TFButton(title: "\(L("clipboard.action.quickLook")) · \(L("screenshot.stitch.spaceKey"))",
                     systemImage: "arrow.up.left.and.arrow.down.right", kind: .plain, iconOnly: true) {
                picker.isQuickLooking = true
            }
            .accessibilityIdentifier("screenshot.stitch.quickLook")
            TFButton(title: L(isPicked ? "screenshot.stitch.remove" : "screenshot.stitch.pick"),
                     systemImage: isPicked ? "minus" : "plus", shortcutHint: "↩") {
                // Return can come before the button is drawn for the image ↑ or ↓ just moved to.
                if let id = picker.current?.id { perform(.togglePick(id)) }
            }
            .fixedSize()
            .keyboardShortcut(.defaultAction)
            .disabled(!isPicked && picker.isFull)
            .accessibilityIdentifier("screenshot.stitch.togglePick")
        }
        .lineLimit(1)
    }

    // MARK: Actions

    /// The ways to add images that were not copied.
    @ViewBuilder
    private var sources: some View {
        TFButton(title: L("screenshot.stitch.add.file"), systemImage: "folder", shortcutHint: "⌘O") {
            perform(.addFiles)
        }
        .accessibilityIdentifier("screenshot.stitch.add.file")
        TFButton(title: L("screenshot.stitch.add.capture"), systemImage: "camera.viewfinder", shortcutHint: "⌘N") {
            perform(.capture)
        }
        .disabled(picker.isFull)
        .accessibilityIdentifier("screenshot.stitch.add.capture")
    }

    @ViewBuilder
    private var actions: some View {
        if !isEmpty { sources }
        Spacer()
        // With nothing joined yet there is nothing to go back to: the window's own button closes it.
        if picker.hasStrip {
            TFButton(title: L("screenshot.beautify.cancel"), shortcutHint: "esc") { perform(.cancel) }
                .accessibilityIdentifier("screenshot.stitch.pick.cancel")
        }
        let count = picker.picked.count
        TFButton(title: count > 0 ? L("screenshot.stitch.join", count) : L("clipboard.action.stitchImages"),
                 systemImage: "checkmark", kind: .primary, shortcutHint: "⌘J") { perform(.stitch) }
            .keyboardShortcut("j", modifiers: .command)
            .disabled(count == 0)
            .accessibilityIdentifier("screenshot.stitch.join")
    }

    private var shortcuts: some View {
        ZStack {
            Button("") { perform(.cancel) }.keyboardShortcut(.cancelAction)
            Button("") { picker.moveHighlight(by: -1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { picker.moveHighlight(by: 1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { if picker.current != nil { picker.isQuickLooking.toggle() } }
                .keyboardShortcut(.space, modifiers: [])
        }
        .screenshotHiddenShortcuts()
    }
}

/// One image in the list: its thumbnail over the app it came from and when.
struct ScreenshotStitchPickRow: View {
    let picker: ScreenshotStitchPicker
    let candidate: ScreenshotStitchPicker.Candidate
    let metrics: ScreenshotStitchMetrics
    let isSelected: Bool
    let isHovered: Bool

    @State private var thumbnail: CGImage?

    var body: some View {
        ScreenshotStitchThumbnail(
            image: thumbnail ?? picker.cachedThumbnail(of: candidate),
            size: CGSize(width: metrics.thumbnailWidth,
                         height: metrics.thumbnailHeight(for: candidate.entry.imagePixelSize ?? .zero)),
            isSelected: isSelected, isHovered: isHovered, caption: ScreenshotStitchPicker.caption(of: candidate)
        ) { EmptyView() }
            .contentShape(Rectangle())
            .task(id: candidate.id) { thumbnail = await picker.thumbnail(of: candidate) }
    }
}

/// An image as large as the space allows. A long one is shown at reading width from its start and scrolls, rather
/// than shrunk to a sliver.
struct ScreenshotStitchLargeImage: View {
    /// When an image counts as long, and how wide it is shown then.
    struct Fit: Equatable {
        /// Taller than this many times its width.
        var longRatio: CGFloat
        var readingWidth: CGFloat

        /// A phone screenshot is shown whole.
        static let preview = Fit(longRatio: 2.6, readingWidth: 600)
        static let quickLook = Fit(longRatio: 2, readingWidth: 720)
    }

    let picker: ScreenshotStitchPicker
    let candidate: ScreenshotStitchPicker.Candidate
    var fit: Fit = .preview

    @State private var loaded: (id: String, image: CGImage?)?

    var body: some View {
        GeometryReader { geometry in
            let layout = Self.layout(candidate.entry.imagePixelSize ?? .zero, in: geometry.size, fit: fit)
            Group {
                if layout.scrolls.isEmpty {
                    picture(layout.size)
                } else {
                    ScrollView(layout.scrolls) { picture(layout.size) }
                        // A new image starts from its top again.
                        .id(candidate.id)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .task(id: candidate.id) {
            let id = candidate.id
            guard let pixels = picker.pixels(of: candidate) else { return }
            let image = await ScreenshotStitchPicker.largeImage(pixels)
            if !Task.isCancelled { loaded = (id, image) }
        }
    }

    @ViewBuilder
    private func picture(_ size: CGSize) -> some View {
        let current = loaded?.id == candidate.id ? loaded : nil
        ZStack {
            if let image = current?.image ?? picker.cachedThumbnail(of: candidate) {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
            } else if current != nil {
                ClipboardMissingThumbnail()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(ScreenshotControls.ink.opacity(0.15)))
        .accessibilityElement()
        .accessibilityLabel(ScreenshotStitchPicker.details(of: candidate).joined(separator: " · "))
    }

    /// The size `pixels` is shown at in `area`, never enlarged, and the direction it scrolls in.
    static func layout(_ pixels: CGSize, in area: CGSize, fit: Fit = .preview) -> (size: CGSize, scrolls: Axis.Set) {
        guard pixels.width > 0, pixels.height > 0, area.width > 0, area.height > 0 else { return (.zero, []) }
        let fitted = ScreenshotStitchPreview.fit(pixels, in: CGRect(origin: .zero, size: area)).size
        let width = min(fit.readingWidth, pixels.width, area.width)
        if fitted.width < width, pixels.height > pixels.width * fit.longRatio {
            return (CGSize(width: width, height: pixels.height * width / pixels.width), .vertical)
        }
        let minimumHeight: CGFloat = 240
        if fitted.height < min(minimumHeight, pixels.height, area.height), pixels.width > pixels.height * 3 {
            let height = min(minimumHeight, pixels.height, area.height)
            return (CGSize(width: pixels.width * height / pixels.height, height: height), .horizontal)
        }
        return (fitted, [])
    }
}

/// Space: the highlighted image over the whole window. Space, esc or ✕ closes it; ↑ and ↓ show the others.
struct ScreenshotStitchQuickLook: View {
    @ObservedObject var picker: ScreenshotStitchPicker
    let candidate: ScreenshotStitchPicker.Candidate

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                TFButton(title: L("imageHost.toast.close"), systemImage: "xmark", kind: .plain, iconOnly: true) {
                    picker.isQuickLooking = false
                }
                    .accessibilityIdentifier("screenshot.stitch.quickLook.close")
                Text(ScreenshotStitchPicker.sourceName(of: candidate) ?? candidate.entry.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                ClipboardStitchBadge(order: picker.order(of: candidate.id))
            }
            .padding(.horizontal, 8)
            .frame(height: 42)
            ScreenshotStitchLargeImage(picker: picker, candidate: candidate, fit: .quickLook)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .background(RoundedRectangle(cornerRadius: TFMetrics.cardCornerRadius).fill(AskTheme.popoverSurface))
        .overlay(RoundedRectangle(cornerRadius: TFMetrics.cardCornerRadius)
            .strokeBorder(AskTheme.floatingBorder, lineWidth: TFMetrics.borderWidth))
        .padding(10)
        .background(Color.black.opacity(0.35))
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("screenshot.stitch.quickLook.view")
    }
}
