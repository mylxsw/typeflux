import AppKit
import SwiftUI

/// The clipboard panel: search, type tabs, the grouped list with an optional preview pane, and
/// an action footer.
struct ClipboardPanelView: View {
    /// Width of the compact panel when no preview is shown.
    static let width: CGFloat = 512
    static let height: CGFloat = 560

    /// How the expanded panel divides its width between the list and the preview pane.
    struct Split: Equatable {
        let list: CGFloat
        let preview: CGFloat
    }

    /// Tabs share the same expanded width, but give their space to what they show: images get a
    /// smaller list and a larger preview, while snippets and transcriptions favor readable text.
    static func split(for category: ClipboardCategory) -> Split {
        switch category {
        case .all: Split(list: width, preview: ClipboardPreviewPane.width)
        case .snippet, .voice: Split(list: 440, preview: 352)
        case .screenshot: Split(list: 176, preview: 616)
        }
    }

    static func size(showsPreview: Bool, category: ClipboardCategory = .all) -> NSSize {
        let split = split(for: category)
        return NSSize(width: showsPreview ? split.list + split.preview : width, height: height)
    }

    private static let listSpace = "ClipboardPanelView.list"

    @ObservedObject var thumbnails = ClipboardThumbnailSession()
    @ObservedObject var model: ClipboardPanelModel
    let focusRequest: Int
    @ObservedObject var focusSignal = ClipboardPanelFocusSignal()
    /// Read from settings each time the panel opens.
    var interfaceStyle: InterfaceStyle? = nil
    @Environment(\.interfaceStyle) private var environmentStyle
    @ObservedObject var layout = ClipboardPanelLayout()
    @FocusState private var searchFocused: Bool
    @State private var hoveredIndex: Int?
    @State private var showingNumberHints = false
    @State private var rowFrames = ClipboardRowFrames()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.askGlassMaterialOverride) private var materialOverride

    private var effectiveStyle: InterfaceStyle { interfaceStyle ?? environmentStyle }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider().opacity(0.6)
            HStack(spacing: 0) {
                list.frame(width: split.list)
                if model.showsPreview || split.preview > 0 {
                    preview
                }
            }
            .animation(model.showsPreview ? searchTransition : nil, value: model.isSearching)
            Divider().opacity(0.6)
            footer
        }
        .frame(width: viewportWidth, height: Self.height)
        .foregroundStyle(StudioTheme.textPrimary)
        .background(AskGlassBackground(
            material: materialOverride ?? AskGlassMaterial.resolve(reduceTransparency: reduceTransparency,
                                                                   style: effectiveStyle),
            corner: 16, opaqueFill: AskTheme.launcherSurface
        ))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(AskTheme.floatingBorder, lineWidth: contrast == .increased ? 1 : 0.5)
        )
        .overlay(alignment: .bottom) { noticeToast }
        .overlay { if model.editingText != nil { ClipboardEditBeforePaste(model: model) } }
        .overlay { if model.snippetDraft != nil { ClipboardSnippetEditor(model: model) } }
        .overlay(alignment: .bottom) {
            if model.pendingConfirmation == nil, !model.stitchSelection.isEmpty {
                ClipboardStitchBar(count: model.stitchSelection.count, onCancel: model.clearStitchSelection) {
                    model.stitchPicked(fallback: nil)
                }
            }
            if let pending = model.pendingConfirmation {
                ClipboardConfirmationBar(
                    message: pending.message, onCancel: model.cancelPending, onConfirm: model.confirmPending
                )
            }
        }
        .environment(\.askLauncherNumberHints, showingNumberHints)
        .environment(\.interfaceStyle, effectiveStyle)
        .background(AskLauncherCommandMonitor { showingNumberHints = $0 })
        .onAppear { searchFocused = true }
        .onChange(of: focusRequest) { _ in searchFocused = true }
        .onChange(of: focusSignal.generation) { _ in searchFocused = true }
        .onChange(of: model.snippetDraft == nil) { closed in
            if closed { searchFocused = true }
        }
        .onChange(of: model.editingText == nil) { closed in
            if closed { searchFocused = true }
        }
    }

    private var layoutCategory: ClipboardCategory { model.isSearching ? .all : model.category }
    private var searchTransition: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.15) }

    private var viewportWidth: CGFloat {
        layout.width ?? Self.size(showsPreview: model.showsPreview, category: layoutCategory).width
    }

    /// The live list and preview widths during the show/hide resize. The list narrows toward the
    /// tab's target while the preview takes the remaining space, so the split animates together.
    private var split: Split {
        let target = Self.split(for: layoutCategory)
        let expanded = target.list + target.preview
        let compact = Self.width
        let progress = expanded > compact
            ? min(max((viewportWidth - compact) / (expanded - compact), 0), 1)
            : (model.showsPreview ? 1 : 0)
        let listWidth = compact + (target.list - compact) * progress
        return Split(list: listWidth, preview: max(0, viewportWidth - listWidth))
    }

    /// Keep the content mounted during collapse and reveal it from the list's right edge.
    private var preview: some View {
        let entry = model.previewEntry ?? model.selectedEntry
        return ClipboardPreviewPane(entry: entry, isMissing: entry.map(model.isMarkedMissing) ?? false,
                                    width: Self.split(for: layoutCategory).preview,
                                    fillsMediaPreview: layoutCategory == .screenshot)
            .environment(\.askContextImageAccess, model.showsPreview ? thumbnails.access(for: entry) : .init())
            .id(entry?.id)
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 0.5)
            }
            .opacity(min(1, split.preview / ClipboardPreviewPane.width))
            .frame(width: split.preview, alignment: .leading)
            .clipped()
            .allowsHitTesting(model.showsPreview)
            .accessibilityHidden(!model.showsPreview)
    }
}

// MARK: - Search bar

extension ClipboardPanelView {
    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(StudioTheme.textSecondary)
            if let app = model.appFilter {
                ClipboardAppFilterChip(app: app) {
                    model.setAppFilter(nil)
                    searchFocused = true
                }
            }
            TextField(L("clipboard.search.placeholder"), text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($searchFocused)
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(StudioTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help(L("clipboard.search.clear"))
            }
            if !model.isSearching {
                ClipboardCategoryTabs(model: model) { searchFocused = true }
            }
            ClipboardPanelToolbar(model: model)
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .frame(height: 54)
        .animation(searchTransition, value: model.isSearching)
    }

    // MARK: - List

    private var list: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.rows) { row in
                            if let header = row.header {
                                Text(header.title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(StudioTheme.textSecondary)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 10)
                                    .padding(.bottom, 4)
                            }
                            rowView(row)
                                .id(row.entry.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .coordinateSpace(name: Self.listSpace)
                .overlay { if model.visibleEntries.isEmpty { emptyState } }
                .overlay {
                    ClipboardMarqueeSelectArea(
                        onShiftClick: { point in
                            let frames = rowFrames.frames
                            guard let index = frames.first(where: { $0.value.contains(point.y) })?.key else { return }
                            model.extendStitch(to: index)
                        },
                        onMarquee: { rect in
                            model.selectStitch(overlapping: rowFrames.frames, span: rect.minY ... rect.maxY)
                        }
                    )
                }
                .onPreferenceChange(ClipboardRowFramesKey.self) { frames in
                    rowFrames.frames = frames
                    rowFrames.viewportHeight = geometry.size.height
                    if let first = ClipboardPanelModel.firstFullyVisibleIndex(
                        frames: frames, viewportHeight: geometry.size.height
                    ) {
                        model.updateFirstVisibleIndex(first)
                    }
                }
                .onChange(of: model.selectedIndex) { index in
                    reveal(index, proxy: proxy)
                }
                .onChange(of: model.scrollToTopRequest) { _ in
                    if let first = model.rows.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
        }
    }

    private func rowView(_ row: ClipboardPanelModel.Row) -> some View {
        let index = row.index
        return ClipboardPanelRow(
            entry: row.entry,
            index: index,
            isSelected: index == model.selectedIndex,
            isHovered: hoveredIndex == index,
            isMissing: model.isMarkedMissing(row.entry),
            number: showingNumberHints ? model.shortcutNumber(at: index) : nil,
            stitchOrder: model.stitchOrder(of: row.entry),
            showsCategory: model.isSearching,
            onClick: { model.click(index: index, clickCount: $0) },
            onCommandClick: { model.toggleStitch(at: index) },
            onPress: { model.select(index: index) },
            onPerform: { model.perform($0, at: index) },
            onDragEnded: { model.dragEnded(accepted: $0) },
            onHover: { hovering in
                if hovering {
                    hoveredIndex = index
                } else if hoveredIndex == index {
                    hoveredIndex = nil
                }
            }
        )
        .equatable()
        .environment(\.askContextImageAccess, thumbnails.access(for: row.entry))
        .background(GeometryReader { proxy in
            let frame = proxy.frame(in: .named(Self.listSpace))
            Color.clear.preference(key: ClipboardRowFramesKey.self, value: [index: frame.minY ... frame.maxY])
        })
    }

    /// Scrolls only when the row is not already fully on screen, without animation.
    private func reveal(_ index: Int, proxy: ScrollViewProxy) {
        guard model.visibleEntries.indices.contains(index) else { return }
        if let frame = rowFrames.frames[index], frame.lowerBound >= 0, frame.upperBound <= rowFrames.viewportHeight {
            return
        }
        let anchor: UnitPoint = index >= model.firstVisibleIndex ? .bottom : .top
        proxy.scrollTo(model.visibleEntries[index].id, anchor: anchor)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 30, weight: .light))
            Text(model.isSearching ? L("clipboard.search.noResults", model.query) : L(model.category.emptyKey))
                .font(.system(size: 12.5))
        }
        .foregroundStyle(StudioTheme.textSecondary)
    }

}

// MARK: - Footer

extension ClipboardPanelView {
    private var footer: some View {
        HStack(spacing: 2) {
            Text(L("clipboard.footer.count", model.visibleEntries.count))
                .font(.system(size: 11.5))
                .foregroundStyle(StudioTheme.textSecondary)
            if model.isRecordingPaused {
                ClipboardPausedChip { model.send(.togglePause) }
            }
            Spacer()
            if let entry = model.selectedEntry {
                if entry.kind.isTextual == false {
                    footerButton(.quickLook, entry: entry)
                }
                if entry.snippet == nil {
                    footerButton(.togglePin, entry: entry)
                    Divider().frame(height: 14).padding(.horizontal, 4)
                }
                footerButton(.paste, entry: entry, primary: true)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 40)
    }

    private func footerButton(_ action: ClipboardEntryAction, entry: ClipboardEntry, primary: Bool = false) -> some View {
        Button {
            model.perform(action)
        } label: {
            HStack(spacing: 6) {
                Text(action.title(for: entry))
                if let shortcut = action.shortcutLabel {
                    ClipboardKeycap(text: shortcut)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(primary ? StudioTheme.textPrimary : StudioTheme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.isEnabled(action, for: entry))
    }

    @ViewBuilder
    private var noticeToast: some View {
        if let notice = model.notice {
            HStack(spacing: 8) {
                Text(notice)
                if model.noticeOffersServices {
                    Button(L("settings.services.title")) { model.send(.openServices) }
                        .accessibilityIdentifier("clipboard.previewService")
                }
            }
                .font(.system(size: 12))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .styledGlassBackground(in: RoundedRectangle(cornerRadius: 8, style: .continuous), cornerRadius: 8)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                .padding(.bottom, 52)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

/// A small rounded key label such as `⌘P`.
struct ClipboardKeycap: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(StudioTheme.textSecondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(colorScheme == .light ? AskTheme.keycapSurface : Color.primary.opacity(0.1)))
            .overlay {
                if colorScheme == .light {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(AskTheme.separator, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
    }
}
