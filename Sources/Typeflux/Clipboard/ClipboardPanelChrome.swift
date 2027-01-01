import SwiftUI

/// The more menu, right of the clipboard panel's type tabs.
struct ClipboardPanelToolbar: View {
    @ObservedObject var model: ClipboardPanelModel
    /// The shelf previews in a floating window rather than a side pane.
    var style: ClipboardPanelStyle = .list

    var body: some View {
        moreMenu
    }

    private var moreMenu: some View {
        Menu {
            Button(L(model.isRecordingPaused ? "clipboard.toolbar.resume" : "clipboard.toolbar.pause")) {
                model.send(.togglePause)
            }
            Button(L(previewTitleKey)) {
                model.togglePreview()
            }
            Menu(L("clipboard.settings.style")) {
                ForEach(ClipboardPanelStyle.allCases) { option in
                    Button {
                        model.onPanelStyleChange?(option)
                    } label: {
                        if option == style {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            }
            Divider()
            Button(L("clipboard.toolbar.settings")) { model.send(.openSettings) }
            Divider()
            Button(L("clipboard.menu.clearUnpinned"), role: .destructive) { model.requestClearUnpinned() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(model.isRecordingPaused ? Color.orange : StudioTheme.textSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("clipboard.toolbar.more"))
        .accessibilityLabel(L("clipboard.toolbar.more"))
    }

    private var previewTitleKey: String {
        switch style {
        case .list: model.showsPreview ? "clipboard.menu.hidePreview" : "clipboard.menu.showPreview"
        case .shelf: model.showsPreview ? "clipboard.shelf.hidePreview" : "clipboard.shelf.showPreview"
        }
    }
}

/// The app the list is filtered to, in the search bar, with a button to show every app again.
struct ClipboardAppFilterChip: View {
    let app: ClipboardAppFilter
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text(app.name)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Button(action: onClear) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.plain)
            .help(L("clipboard.filter.clear"))
            .accessibilityLabel(L("clipboard.filter.clear"))
        }
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.15), in: Capsule())
        .fixedSize()
    }
}

/// The footer's pause notice. Clicking resumes recording.
struct ClipboardPausedChip: View {
    let onResume: () -> Void

    var body: some View {
        Button(action: onResume) {
            HStack(spacing: 5) {
                Circle().fill(Color.orange).frame(width: 6, height: 6)
                Text(L("clipboard.footer.paused"))
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.orange.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.leading, 8)
        .help(L("clipboard.toolbar.resume"))
    }
}

/// `⌘E`: edit the text, then paste it with `⌘↩`. The stored entry is unchanged.
struct ClipboardEditBeforePaste: View {
    @ObservedObject var model: ClipboardPanelModel
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.25)
            VStack(alignment: .leading, spacing: 10) {
                Text(L("clipboard.edit.title"))
                    .font(.system(size: 13, weight: .semibold))
                TextEditor(text: Binding(get: { model.editingText ?? "" }, set: { model.editingText = $0 }))
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .focused($focused)
                HStack(spacing: 8) {
                    Text(L("clipboard.edit.hint"))
                        .font(.system(size: 11))
                        .foregroundStyle(StudioTheme.textSecondary)
                    Spacer()
                    Button(L("clipboard.edit.cancel"), action: model.cancelEdit)
                    Button(L("clipboard.action.paste"), action: model.commitEdit)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
            .frame(width: 520, height: 320)
            .background(AskTheme.launcherSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
        }
        .onAppear { focused = true }
    }
}

/// Asks before a destructive panel command; Return confirms and Escape cancels.
struct ClipboardConfirmationBar: View {
    let message: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
            Text(message)
                .font(.system(size: 12))
                .lineLimit(2)
            Spacer()
            Button(L("clipboard.edit.cancel"), action: onCancel)
            Button(L("clipboard.action.delete"), role: .destructive, action: onConfirm)
                .buttonStyle(.borderedProminent)
                .tint(.red)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .styledGlassBackground(in: RoundedRectangle(cornerRadius: 10, style: .continuous), cornerRadius: 10)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        .padding(.horizontal, 12)
        .padding(.bottom, 48)
    }
}

/// Shown while images are picked with ⌘-click: how many, and the button that stitches them. Its buttons are the
/// footer's: a title and its key, no bezel.
struct ClipboardStitchBar: View {
    let count: Int
    let onCancel: () -> Void
    let onStitch: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.split.1x2")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AskTheme.accent)
            Text(L("clipboard.stitch.selected", count))
                .font(.system(size: 12))
                .foregroundStyle(StudioTheme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            button(L("clipboard.edit.cancel"), key: "esc", action: onCancel)
                .accessibilityIdentifier("clipboard.stitch.cancel")
            button(L("clipboard.action.stitchImages"), key: "⌘J", primary: true, action: onStitch)
                .accessibilityIdentifier("clipboard.stitch")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 40)
        .styledGlassBackground(in: RoundedRectangle(cornerRadius: 10, style: .continuous), cornerRadius: 10)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        .padding(.horizontal, 12)
        .padding(.bottom, 48)
        .frame(maxWidth: 640)
    }

    private func button(_ title: String, key: String, primary: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).fontWeight(primary ? .semibold : .regular)
                ClipboardKeycap(text: key)
            }
            .font(.system(size: 12))
            .foregroundStyle(primary ? AskTheme.accent : StudioTheme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The numbered circle on an entry picked for stitching.
struct ClipboardStitchBadge: View {
    let order: Int?

    var body: some View {
        if let order {
            Text("\(order)")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(minWidth: 20, minHeight: 20)
                .background(Circle().fill(AskTheme.accent))
                .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
                .padding(6)
                .allowsHitTesting(false)
                .accessibilityLabel(L("clipboard.stitch.order", order))
        }
    }
}

/// The category tabs, shared by the list panel and the shelf.
struct ClipboardCategoryTabs: View {
    @ObservedObject var model: ClipboardPanelModel
    /// Called after a tab is clicked, to hand focus back to the search field.
    var onSelect: () -> Void = {}
    @Namespace private var tabNamespace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(ClipboardCategory.allCases.enumerated()), id: \.element) { index, category in
                let selected = model.category == category
                Text(category.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 64)
                    .help(category.fullTitle)
                    .accessibilityLabel(category.fullTitle)
                    .foregroundStyle(selected ? StudioTheme.textPrimary : StudioTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.1))
                                .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                                .matchedGeometryEffect(id: "tab", in: tabNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            model.selectCategory(category)
                        }
                        onSelect()
                    }
                    .modifier(AskLauncherShortcutBadge(
                        key: AskLauncherNumberShortcuts.number(at: index).map(String.init),
                        leadingInset: 0, topInset: 20, alignment: .top
                    ))
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: model.category)
        // The search field shrinks before the tab titles wrap.
        .fixedSize()
    }
}
