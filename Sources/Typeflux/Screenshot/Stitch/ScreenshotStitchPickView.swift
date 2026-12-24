import SwiftUI

/// Choosing images in the stitch window: the list on the left, the highlighted image large on the right.
/// Click to look, double-click or Return to pick; the numbers are the order they are joined in.
struct ScreenshotStitchPickView: View {
    @ObservedObject var picker: ScreenshotStitchPicker
    let textColor: Color
    let perform: (ScreenshotStitchView.Action) -> Void

    @State private var hovered: String?

    private var isEmpty: Bool { picker.rows.isEmpty && !picker.isLoading }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            sidebar
                .screenshotStitchSidebar()
            VStack(alignment: .leading, spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                if let current = picker.current {
                    ClipboardDetailGrid(rows: ScreenshotStitchPicker.detailRows(of: current))
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                }
                actions
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
        }
        .background(shortcuts)
    }

    // MARK: List

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ScreenshotControls.menuRow("camera.viewfinder", L("screenshot.stitch.add.capture"), shortcut: "⌘N") {
                    perform(.capture)
                }
                .disabled(picker.isFull)
                .opacity(picker.isFull ? 0.4 : 1)
                .accessibilityIdentifier("screenshot.stitch.add.capture")
                ScreenshotControls.menuRow("folder", L("screenshot.stitch.add.file"), shortcut: "⌘O") {
                    perform(.addFiles)
                }
                .accessibilityIdentifier("screenshot.stitch.add.file")
            }
            .padding(8)
            ScreenshotPanelDivider()
            if isEmpty {
                ScreenshotControls.caption(L("screenshot.stitch.add.noClipboard"))
                    .padding(.top, 22)
                Spacer(minLength: 0)
            } else {
                list
            }
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(picker.rows) { row in
                        if let header = row.header {
                            Text(header)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(StudioTheme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                        }
                        self.row(row.candidate).id(row.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .onChange(of: picker.highlighted) { id in
                // Without an anchor the list scrolls only when the row is not in view.
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func row(_ candidate: ScreenshotStitchPicker.Candidate) -> some View {
        ScreenshotStitchPickRow(picker: picker, candidate: candidate,
                                isSelected: picker.highlighted == candidate.id, isHovered: hovered == candidate.id,
                                order: picker.order(of: candidate.id))
            .overlay(ClipboardRowClickArea(
                onClick: { clicks in if clicks == 2 { perform(.togglePick(candidate.id)) } },
                onPress: { picker.highlight(candidate.id) },
                onCommandClick: { perform(.togglePick(candidate.id)) }
            ))
            .onHover { hovered = $0 ? candidate.id : (hovered == candidate.id ? nil : hovered) }
            .accessibilityElement(children: .combine)
            .accessibilityAction { picker.highlight(candidate.id) }
            .accessibilityAddTraits(picker.highlighted == candidate.id ? .isSelected : [])
            .accessibilityIdentifier("screenshot.stitch.candidate")
    }

    // MARK: Large image

    @ViewBuilder
    private var content: some View {
        if let current = picker.current {
            ScreenshotStitchLargeImage(picker: picker, candidate: current)
                .accessibilityIdentifier("screenshot.stitch.large")
        } else if isEmpty {
            ScreenshotStitchEmptyState(text: L("screenshot.stitch.pick.empty"), textColor: textColor)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 10) {
            if picker.current != nil {
                Button { picker.isQuickLooking = true } label: {
                    Text("\(L("clipboard.action.quickLook"))  \(L("screenshot.stitch.spaceKey"))")
                        .foregroundStyle(textColor.opacity(0.6))
                        .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("screenshot.stitch.quickLook")
            }
            Spacer()
            ScreenshotPanelButtons.plain(L("screenshot.beautify.cancel")) { perform(.cancel) }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("screenshot.stitch.pick.cancel")
            if let current = picker.current {
                let isPicked = picker.order(of: current.id) != nil
                let isEnabled = isPicked || !picker.isFull
                ScreenshotControls.textOption(
                    "\(L(isPicked ? "screenshot.stitch.remove" : "screenshot.stitch.add"))  ↩", isOn: true
                ) {
                    // Return can come before the button is drawn for the image ↑ or ↓ just moved to.
                    if let id = picker.current?.id { perform(.togglePick(id)) }
                }
                    .accessibilityRemoveTraits(.isSelected)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isEnabled)
                    .opacity(isEnabled ? 1 : 0.4)
                    .accessibilityIdentifier("screenshot.stitch.togglePick")
            }
            ScreenshotPanelButtons.primary("\(L("clipboard.action.stitchImages"))  ⌘J", symbol: "checkmark",
                                           isEnabled: !picker.picked.isEmpty) { perform(.stitch) }
                .keyboardShortcut("j", modifiers: .command)
                .accessibilityIdentifier("screenshot.stitch.join")
        }
        .font(.system(size: 12))
    }

    private var shortcuts: some View {
        ZStack {
            Button("") { picker.moveHighlight(by: -1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { picker.moveHighlight(by: 1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { if picker.current != nil { picker.isQuickLooking.toggle() } }
                .keyboardShortcut(.space, modifiers: [])
        }
        .screenshotHiddenShortcuts()
    }
}

/// One image in the list, drawn like a clipboard panel row: its app, a thumbnail and one line about it.
struct ScreenshotStitchPickRow: View {
    let picker: ScreenshotStitchPicker
    let candidate: ScreenshotStitchPicker.Candidate
    let isSelected: Bool
    let isHovered: Bool
    let order: Int?

    @State private var thumbnail: CGImage?

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            ClipboardEntryLeadingIcon(entry: candidate.entry)
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    AskTheme.raisedSurface
                    if let image = thumbnail ?? picker.cachedThumbnail(of: candidate) {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    }
                }
                .frame(width: min(ClipboardInlineMedia.thumbnailWidth(for: candidate.entry.imagePixelSize), 180),
                       height: ClipboardInlineMedia.height)
                .clipboardMediaFrame()
                Text(ScreenshotStitchPicker.details(of: candidate).joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(StudioTheme.textTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .clipboardRowBackground(isSelected: isSelected, isHovered: isHovered)
        .overlay(alignment: .topTrailing) { ClipboardStitchBadge(order: order) }
        .contentShape(Rectangle())
        .task(id: candidate.id) { thumbnail = await picker.thumbnail(of: candidate) }
    }
}

/// An image as large as the space allows. A long one is shown at reading width from its start and scrolls, rather
/// than shrunk to a sliver.
struct ScreenshotStitchLargeImage: View {
    nonisolated static let readingWidth: CGFloat = 500

    let picker: ScreenshotStitchPicker
    let candidate: ScreenshotStitchPicker.Candidate
    /// Narrower than this when shown whole, the image scrolls instead.
    var minimumWidth: CGFloat = Self.readingWidth

    @State private var loaded: (id: String, image: CGImage?)?

    var body: some View {
        GeometryReader { geometry in
            let layout = Self.layout(candidate.entry.imagePixelSize ?? .zero, in: geometry.size,
                                     minimumWidth: minimumWidth)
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
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement()
        .accessibilityLabel(ScreenshotStitchPicker.details(of: candidate).joined(separator: " · "))
    }

    /// The size `pixels` is shown at in `area`, never enlarged, and the direction it scrolls in.
    static func layout(_ pixels: CGSize, in area: CGSize, minimumWidth: CGFloat) -> (size: CGSize, scrolls: Axis.Set) {
        guard pixels.width > 0, pixels.height > 0, area.width > 0, area.height > 0 else { return (.zero, []) }
        let fitted = ScreenshotStitchPreview.fit(pixels, in: CGRect(origin: .zero, size: area)).size
        if fitted.width < min(minimumWidth, pixels.width, area.width), pixels.height > pixels.width {
            let width = min(readingWidth, pixels.width, area.width)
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
                ScreenshotControls.iconButton("xmark", help: L("imageHost.toast.close")) {
                    picker.isQuickLooking = false
                }
                    .accessibilityLabel(L("imageHost.toast.close"))
                    .accessibilityIdentifier("screenshot.stitch.quickLook.close")
                Text(ScreenshotStitchPicker.sourceName(of: candidate) ?? candidate.entry.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                ClipboardStitchBadge(order: picker.order(of: candidate.id))
            }
            .padding(.horizontal, 8)
            .frame(height: 38)
            ScreenshotStitchLargeImage(picker: picker, candidate: candidate, minimumWidth: 300)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(AskTheme.popoverSurface))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AskTheme.floatingBorder, lineWidth: 0.5))
        .padding(10)
        .background(Color.black.opacity(0.35))
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("screenshot.stitch.quickLook.view")
    }
}

/// The dashed box where images can be dropped.
struct ScreenshotStitchEmptyState: View {
    let text: String
    let textColor: Color

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(textColor.opacity(0.35))
            Text(text)
                .font(.system(size: 12)).foregroundStyle(textColor.opacity(0.55))
        }
        .frame(maxWidth: 360, maxHeight: 200)
        .background(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(textColor.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("screenshot.stitch.empty")
    }
}

extension View {
    /// The card on the left of the stitch window.
    func screenshotStitchSidebar() -> some View {
        frame(width: ScreenshotStitchView.sidebarWidth)
            .frame(maxHeight: .infinity)
            .screenshotPanelCard()
            .padding(.leading, 16)
            .padding(.top, 4)
            .padding(.bottom, 16)
    }

    /// Buttons that exist only for their keys.
    func screenshotHiddenShortcuts() -> some View {
        buttonStyle(.plain)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}
