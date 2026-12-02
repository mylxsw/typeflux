// swiftlint:disable file_length
import AppKit
import SwiftUI

/// What the launcher shows in keyword mode, as one value: the views draw it
/// and its height is known before they do, so the panel can size itself first.
struct AskPluginDisplay: Equatable {
    /// Only the keyword was typed: offer it.
    var hint: AskKeyword?
    var title: String
    var symbol: String
    /// What ⇥ changes, when it changes anything.
    var optionName: String?
    var phase: AskPluginSession.Phase
    var previous: AskPluginOutput?
    /// The result so far while it streams in.
    var partial: AskPluginOutput?
    var comparing = false
    /// 0 is the plugin's row or card, 1 defaults Return to the header's AI action.
    var highlighted = 0
    /// False when there is nothing to ask about (no text, selection or result to
    /// ask on): the header does not offer sending on the plugin's behalf.
    var offersAskAI = true
    /// ⌘S came while the result streams: the star shows it will be saved.
    var savesNoteWhenDone = false
    /// The system monitor (`top`) takes the results' place.
    var systemMonitor = false
    /// This Mac's configuration (`sys`) takes the results' place.
    var systemInfo = false
    var calendar = false
    /// The world clock (`tz`) takes the results' place.
    var worldClock = false
    /// Keep Awake or Lock Keyboard takes the results' place.
    var powerControl: AskSystemCommand?
    var translation = false

    var output: AskPluginOutput? { if case let .done(_, output) = phase { output } else { nil } }
    var permission: AskPluginPermission? {
        if case let .failed(_, failure) = phase { failure.permission } else { nil }
    }
    var asksAI: Bool { offersAskAI && highlighted == 1 }

    /// Whether "Ask AI" has something to ask: typed text, a selection the plugin
    /// works on, or a result that offers asking about itself.
    static func offersAskAI(question: String, selection: String?, usesSelection: Bool,
                            output: AskPluginOutput?) -> Bool {
        if !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if usesSelection, let selection, !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return output?.askAIAction != nil
    }
    /// A workflow's actions after this run, success or failure.
    var followUp: AskWorkflowFollowUp? {
        switch phase {
        case let .done(_, output): output.followUp
        case let .failed(_, failure): failure.followUp
        default: nil
        }
    }
}

/// The keyword as a chip at the start of the launcher's editor: "文A 翻译 → 日语".
struct AskKeywordChip: View {
    var title: String
    var symbol: String
    var detail: String?
    var tint: Color = AskTheme.accent
    var keyword: AskKeyword?
    @AppStorage(AskLauncherFeatureIcons.preferenceKey) private var iconStyle: AskLauncherFeatureIcons.Style = .sculpted

    var body: some View {
        HStack(spacing: 6) {
            if let keyword, let name = AskLauncherFeatureIcons.name(for: keyword),
               let image = AskLauncherFeatureIcons.image(for: name, style: iconStyle) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: 20, height: 20).accessibilityHidden(true)
            } else {
                Image(systemName: symbol).aiSymbolTint(symbol)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(tint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            Text(title).font(.system(size: 13, weight: .semibold))
            if let detail {
                Text("→ " + detail).font(.system(size: 12.5)).opacity(0.8)
            }
        }
        .foregroundStyle(tint)
        .padding(.leading, 5).padding(.trailing, 10)
        .frame(height: 30)
        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(detail.map { title + " → " + $0 } ?? title)
        .accessibilityIdentifier("ask.plugin.keyword")
    }
}

/// The results area in keyword mode: a plugin row, flat list or result card.
struct AskPluginResultsView: View {
    @State private var pointer = AskSearchPointer(position: NSEvent.mouseLocation)
    var display: AskPluginDisplay
    var question: String
    var minimumHeight: CGFloat = 0
    /// Space available in the expanded launcher, including the section heading.
    var viewportHeight: CGFloat?
    /// Return on the plugin's row: run, or the result's main action.
    var onMain: () -> Void
    var onAction: (AskPluginAction) -> Void
    var translationSettings: AskTranslationSettingsModel?
    var onAskAI: () -> Void
    var onHighlight: (Int) -> Void
    /// A click on a list's row chooses it (then Return's action runs).
    var onSelectItem: (String) -> Bool = { _ in true }
    var calendarProvider: (any CalendarEventProviding)?

    // Shared with the quick results, so both lists line up.
    static let listPadding = AskQuickResultsView.listPadding
    static let rowSpacing = AskQuickResultsView.rowSpacing
    static let sectionHeight = AskQuickResultsView.sectionHeight
    static let rowHeight: CGFloat = 46
    static let askHeight = AskQuickResultsView.askHeight
    static let cardPadding = EdgeInsets(top: 12, leading: 14, bottom: 10, trailing: 14)
    static let headerHeight: CGFloat = 22
    static let actionsHeight: CGFloat = 24
    static let bodyFont = NSFont.systemFont(ofSize: 15)
    static let bodyLineSpacing: CGFloat = 3
    static let maximumBodyHeight: CGFloat = 168
    static let originalFont = NSFont.systemFont(ofSize: 12.5)
    static let maximumOriginalHeight: CGFloat = 64
    static let noteHeight: CGFloat = 16
    static let skeletonHeight: CGFloat = 44
    static let caret = " ▍"
    static let itemHeight: CGFloat = 48
    static let contentItemHeight = AskQuickResultsView.contentFileHeight
    /// Non-file rows may still display an additional description.
    static let excerptItemHeight: CGFloat = 62
    static let itemSpacing: CGFloat = 4
    /// Longer lists scroll; the launcher does not grow past this many rows.
    static let maximumVisibleItems = 6
    /// Only completed lists offer numbered choices; stale lists shown while running do not.
    static func numberedItemCount(_ display: AskPluginDisplay) -> Int? {
        guard display.hint == nil, case let .done(_, output) = display.phase,
              output.wordCard == nil, !output.items.isEmpty else { return nil }
        return output.items.count
    }
    static let maximumMarkdownHeight: CGFloat = 280
    static let maximumImageHeight: CGFloat = 240
    private static let bodyID = "ask.plugin.body"

    /// The width text wraps to inside a card in the launcher.
    static var textWidth: CGFloat {
        AskMetrics.launcherWidth - AskMetrics.launcherGutter * 2 - listPadding * 2
            - cardPadding.leading - cardPadding.trailing
    }

    static func textHeight(_ text: String, font: NSFont, lineSpacing: CGFloat = 0, width: CGFloat = textWidth) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style]
        )
        return ceil(rect.height)
    }

    static func bodyHeight(_ text: String) -> CGFloat {
        min(maximumBodyHeight, max(22, textHeight(text, font: bodyFont, lineSpacing: bodyLineSpacing)))
    }

    static func originalHeight(_ text: String) -> CGFloat {
        min(maximumOriginalHeight, textHeight(text, font: originalFont))
    }

    /// The rows a list shows at once, and their spacing.
    static func itemsHeight(_ count: Int) -> CGFloat {
        let visible = CGFloat(min(max(count, 1), maximumVisibleItems))
        return visible * itemHeight + (visible - 1) * itemSpacing
    }

    static func itemHeight(_ item: AskPluginItem) -> CGFloat {
        if item.fileHit?.evidence != nil { return contentItemHeight }
        return AskPluginItemRow.showsExcerpt(item) ? excerptItemHeight : itemHeight
    }

    /// As `itemsHeight(_:)`, measuring the visible rows when some carry a passage.
    static func itemsHeight(_ items: [AskPluginItem]) -> CGFloat {
        let visible = items.prefix(maximumVisibleItems)
        guard !visible.isEmpty else { return itemsHeight(0) }
        return visible.reduce(0) { $0 + itemHeight($1) } + CGFloat(visible.count - 1) * itemSpacing
    }

    /// Use the rest of the launcher for a long list instead of stopping at six rows.
    static func listHeight(_ output: AskPluginOutput, viewportHeight: CGFloat?) -> CGFloat {
        let note = output.note == nil ? 0 : 12 + noteHeight
        let chrome = 1 + listPadding * 2 + sectionHeight + rowSpacing + note
        return max(itemsHeight(output.items), (viewportHeight ?? 0) - chrome)
    }

    static func emojiHeight(viewportHeight: CGFloat?) -> CGFloat {
        let chrome = 1 + listPadding * 2 + sectionHeight + rowSpacing
        return max(EmojiResultsView.height, (viewportHeight ?? 0) - chrome)
    }

    /// Heights already measured: the launcher asks for the same text's height several times per update.
    private static let markdownHeights: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 16
        return cache
    }()

    /// Markdown drawn as Ask draws answers, measured at the card's width.
    static func markdownHeight(_ text: String) -> CGFloat {
        min(maximumMarkdownHeight, markdownContentHeight(text))
    }

    static func markdownContentHeight(_ text: String) -> CGFloat {
        if let known = markdownHeights.object(forKey: text as NSString) { return CGFloat(known.doubleValue) }
        let height = measureMarkdown(text)
        markdownHeights.setObject(NSNumber(value: Double(height)), forKey: text as NSString)
        return height
    }

    private static func measureMarkdown(_ text: String) -> CGFloat {
        let storage = NSTextStorage(attributedString: AskMarkdownText.render(text))
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return max(22, ceil(layout.usedRect(for: container).height))
    }

    /// The result's height: a flat list, or a card with header, text (and the
    /// original when comparing), a note and actions.
    static func cardHeight(output: AskPluginOutput?, failure: AskPluginFailure?, comparing: Bool) -> CGFloat {
        if let failure, let permission = failure.permission {
            return AskPluginPermissionView.height(permission: permission, message: failure.message)
        }
        if let stack = output?.translation { return AskTranslationStackView.height(stack, comparing: comparing) }
        if output?.emoji != nil { return EmojiResultsView.height }
        if let output, output.applicationGrid { return AskAppSearchGridView.height(count: output.items.count) }
        if let output, output.wordCard == nil, !output.items.isEmpty {
            return itemsHeight(output.items) + (output.note != nil ? 12 + noteHeight : 0)
        }
        var height = cardPadding.top + headerHeight + 8 + cardPadding.bottom
        if let output, let card = output.wordCard {
            height += AskWordCardView.height(card)
            if output.note != nil { height += 6 + noteHeight }
            height += 10 + actionsHeight
        } else if let output, let image = output.image {
            height += imageSize(image).height
            if output.note != nil { height += 6 + noteHeight }
            height += 10 + actionsHeight
        } else if let output {
            height = textCardChromeHeight(output, comparing: comparing)
                + (output.markdown ? markdownHeight(output.body) : bodyHeight(output.body))
        } else if let failure {
            height += textHeight(failure.message, font: .systemFont(ofSize: 13.5))
                + (failure.retry || !failure.actions.isEmpty ? 10 + actionsHeight : 0)
        } else {
            height += skeletonHeight
        }
        return height
    }

    static func mainHeight(_ display: AskPluginDisplay) -> CGFloat {
        if display.hint != nil { return askHeight }
        switch display.phase {
        case .waiting: return rowHeight
        case .ready: return rowHeight + (display.translation ? 38 : 0)
        case .running:
            return cardHeight(output: display.partial ?? display.previous, failure: nil, comparing: display.comparing)
        case let .done(_, output): return cardHeight(output: output, failure: nil, comparing: display.comparing)
        case let .failed(_, failure): return cardHeight(output: nil, failure: failure, comparing: false)
        }
    }

    /// Everything the list adds to the launcher card.
    static func height(for display: AskPluginDisplay) -> CGFloat {
        if display.systemMonitor { return SystemMonitorLauncherView.height }
        if display.systemInfo { return SystemInfoLauncherView.height }
        if display.calendar { return CalendarLauncherView.height }
        if display.worldClock { return WorldClockLauncherView.height }
        if display.powerControl != nil { return PowerControlLauncherView.height }
        return 1 + listPadding * 2 + (showsSection(for: display) ? sectionHeight + rowSpacing : 0) + mainHeight(display)
    }

    /// What Return and the other keys do now, for the bottom bar.
    static func hint(for display: AskPluginDisplay) -> String {
        if display.permission != nil { return "" }
        // The monitor names its keys in its own footer.
        if display.systemMonitor || display.systemInfo { return "" }
        if display.calendar || display.worldClock || display.powerControl != nil { return "" }
        // The chat button already names this action in the bottom bar.
        if display.hint?.pluginID == AskOpenChatPlugin.id {
            return display.asksAI ? L("ask.launcher.hint") : ""
        }
        // The highlighted row is what Return does; the bar says the same.
        if display.hint != nil {
            return display.asksAI ? L("ask.plugin.hint.keyword") : L("ask.plugin.hint.keyword.enter")
        }
        if (display.output ?? display.partial)?.translation != nil { return L("ask.translation.stack.hint") }
        if display.asksAI { return L("ask.launcher.hint") }
        let option = display.optionName.map { L("ask.plugin.hint.option", $0) }
        let askAI = display.offersAskAI ? L("ask.plugin.hint.askAI") : nil
        let parts: [String?]
        switch display.phase {
        // Esc always closes the launcher; the bar spends its room on other keys.
        case .waiting: return ""
        case let .ready(plan):
            if let action = plan.action(for: .enter) {
                if case .openChat = action.kind { return "" }
                parts = [L("ask.plugin.hint.action", action.title),
                         plan.action(for: .commandEnter).map { L("ask.plugin.hint.commandEnter", $0.title) },
                         plan.action(for: .commandC).map { L("ask.plugin.hint.copy", $0.title) },
                         option, askAI]
            } else {
                parts = [L("ask.plugin.hint.ready"), option]
            }
        case .running: return L("ask.plugin.hint.running")
        case let .done(_, output) where !output.items.isEmpty:
            // A list: what the chosen row's keys do.
            let returnHint = output.action(for: .enter).map { L("ask.plugin.hint.action", $0.title) }
            let optionReturnHint = output.action(for: .optionEnter).map { L("ask.plugin.hint.option.enter", $0.title) }
            let shortcuts = output.emoji == nil ? [returnHint, optionReturnHint] : [optionReturnHint, returnHint]
            parts = shortcuts + [output.selected?.autocomplete.map { _ in L("ask.plugin.hint.complete") }, askAI]
        case let .done(_, output):
            // Without a main action Return does nothing, so the bar leaves it out.
            let main = output.action(for: .enter)?.title
            let keys = main.map { main in
                output.action(for: .optionEnter).map { L("ask.plugin.hint.done", main, $0.title) }
                    ?? L("ask.plugin.hint.action", main)
            }
            // ⇥ changes the option, or does what the result offers for it (translate the text read).
            let tab = option ?? output.action(for: .tab).map { L("ask.plugin.hint.option", $0.title) }
            parts = [keys, tab, askAI]
        case let .failed(_, failure):
            return failure.action(for: .enter).map { L("ask.plugin.hint.action", $0.title) }
                ?? (failure.retry ? L("ask.plugin.hint.failed") : "")
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(AskTheme.separator).frame(height: 1).padding(.horizontal, 12)
            if display.permission != nil {
                main.padding(.horizontal, Self.listPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: Self.rowSpacing) {
                    if Self.showsSection(for: display) {
                        section(Self.sectionTitle(for: display))
                    }
                    main
                        .onContinuousHover { phase in
                            if case .active = phase, pointer.moved(to: NSEvent.mouseLocation) { onHighlight(0) }
                        }
                }
                .padding(Self.listPadding)
                Spacer(minLength: 0)
            }
        }
        .frame(height: viewportHeight ?? max(minimumHeight, Self.height(for: display)), alignment: .top)
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(StudioTheme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .frame(height: Self.sectionHeight, alignment: .bottom)
            .accessibilityAddTraits(.isHeader)
    }

    /// Lists use their plan's heading once, without repeating the plugin and source.
    static func sectionTitle(for display: AskPluginDisplay) -> String {
        if display.hint != nil { return L("ask.plugin.section") }
        switch display.phase {
        case let .done(plan, output) where output.wordCard == nil && !output.items.isEmpty:
            return plan.title
        case let .running(plan):
            if let output = display.partial ?? display.previous, output.wordCard == nil, !output.items.isEmpty {
                return plan.title
            }
        default: break
        }
        return display.title
    }

    @ViewBuilder private var main: some View {
        if let hint = display.hint {
            hintRow(hint)
        } else if let shown = shownCard {
            // Running and completed local lists share one subtree, preserving
            // row and icon state while typing instead of rebuilding the list.
            card(plan: shown.plan, output: shown.output, failure: nil, running: shown.running,
                 streaming: display.partial != nil)
        } else {
            switch display.phase {
            case .waiting:
                row(title: L("ask.plugin.waiting"), meta: [], enabled: false)
            case let .ready(plan):
                if display.translation {
                    VStack(spacing: 8) {
                        AskTranslationStackView(
                            stack: .init(results: [], source: plan.values["source"], target: plan.values["target"] ?? "en",
                                         interface: AppLocalization.shared.language, submitted: false, isLookup: false),
                            original: question, actions: [], onAction: onAction
                        ).languageBar
                        row(title: plan.title, meta: [], enabled: true)
                    }
                } else {
                    row(title: plan.title, meta: plan.meta, enabled: true, action: plan.action(for: .enter))
                }
            case .running, .done: EmptyView()
            case let .failed(plan, failure):
                card(plan: plan, output: nil, failure: failure, running: false)
            }
        }
    }

    private var shownCard: (plan: AskPluginPlan, output: AskPluginOutput?, running: Bool)? {
        switch display.phase {
        case let .running(plan): return (plan, display.partial ?? display.previous, true)
        case let .done(plan, output): return (plan, output, false)
        default: return nil
        }
    }

    private var highlighted: Bool { display.highlighted == 0 }

    private func tile(_ symbol: String) -> some View {
        Image(systemName: symbol).aiSymbolTint(symbol).font(.system(size: 16, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: AskTheme.launcherResultIconSize, height: AskTheme.launcherResultIconSize)
            .background(AskTheme.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func metaChips(_ meta: [AskPluginMeta]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(meta.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(StudioTheme.textTertiary)
                }
                Text(item.text).font(.system(size: 12))
                    .foregroundStyle(item.emphasized ? AskTheme.accent : StudioTheme.textPrimary)
                    .padding(.horizontal, 8).frame(height: 22)
                    .background((item.emphasized ? AskTheme.accent.opacity(0.16) : AskTheme.hoverFill),
                                in: Capsule())
            }
        }
        .fixedSize()
    }

    /// What enters the offered keyword: Return when its row is highlighted, otherwise space or ⇥.
    static func hintRowKeys(_ hint: AskKeyword, highlighted: Bool) -> String {
        if hint.pluginID == AskOpenChatPlugin.id { return "↩" }
        return highlighted ? L("ask.plugin.enter.return") : L("ask.plugin.enter")
    }

    static func rowHint(for action: AskPluginAction?) -> String {
        if case .openChat? = action?.kind { return "↩" }
        return action.map { $0.title + "  ↩" } ?? "↩"
    }

    /// Waiting for input, or ready to run on Return.
    private func row(title: String, meta: [AskPluginMeta], enabled: Bool, action: AskPluginAction? = nil) -> some View {
        Button(action: onMain) {
            HStack(spacing: 12) {
                tile(display.symbol).opacity(enabled ? 1 : 0.45)
                Text(title).font(.system(size: 13.5))
                    .foregroundStyle(enabled ? StudioTheme.textPrimary : StudioTheme.textTertiary)
                    .lineLimit(1)
                metaChips(meta)
                Spacer(minLength: 8)
                if enabled {
                    Text(Self.rowHint(for: action)).font(.system(size: 11.5))
                        .foregroundStyle(StudioTheme.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight)
            .background(highlighted && enabled ? AskTheme.hoverFill : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                if highlighted, enabled {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(AskTheme.accent.opacity(0.55), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier("ask.plugin.row")
    }

    private func hintRow(_ hint: AskKeyword) -> some View {
        Button(action: onMain) {
            HStack(spacing: 12) {
                if let name = AskLauncherFeatureIcons.name(for: hint) {
                    AskPluginItemIcon(icon: .feature(name), symbol: display.symbol, filled: highlighted)
                } else {
                    tile(display.symbol)
                }
                Text(display.title).font(.system(size: 13.5)).foregroundStyle(StudioTheme.textPrimary)
                Text(hint.keyword).font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(StudioTheme.textTertiary)
                if hint.pluginID == AskSystemMonitorPlugin.id {
                    SystemMonitorHintSummary(store: .shared).layoutPriority(-1)
                }
                if hint.pluginID == AskSystemInfoPlugin.id {
                    SystemInfoHintSummary(store: .shared).layoutPriority(-1)
                }
                if hint.pluginID == AskCalendarPlugin.id {
                    CalendarHintSummary(options: hint.options, provider: calendarProvider)
                }
                if hint.pluginID == AskWorldClockPlugin.id {
                    WorldClockHintSummary(options: hint.options).layoutPriority(-1)
                }
                if let command = AskSystemCommand(pluginID: hint.pluginID), command.isPowerControl {
                    PowerControlStatusBadge(command: command)
                }
                Spacer(minLength: 8)
                Text(Self.hintRowKeys(hint, highlighted: highlighted))
                    .font(.system(size: 11.5)).foregroundStyle(StudioTheme.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.askHeight)
            .background(highlighted ? AskTheme.hoverFill : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(display.title)
        .accessibilityHint(hint.pluginID == AskOpenChatPlugin.id ? L("ask.plugin.hint.action", display.title) : L("ask.plugin.enter"))
        .accessibilityIdentifier("ask.plugin.hint")
    }

    /// A result, the previous one dimmed while the next runs, or what went wrong.
    @ViewBuilder
    private func card(plan: AskPluginPlan, output: AskPluginOutput?, failure: AskPluginFailure?, running: Bool,
                      streaming: Bool = false) -> some View {
        if let output, let translation = output.translation {
            AskTranslationStackView(stack: translation, original: output.original, actions: output.actions,
                                    selected: output.selectedItem, starred: output.starred == true, comparing: display.comparing, running: running,
                                    viewportHeight: Self.contentViewportHeight(for: display, viewportHeight: viewportHeight),
                                    defaults: translationSettings?.store.defaults,
                                    onAction: onAction, onSelect: onSelectItem)
                .opacity(running && !streaming ? 0.5 : 1)
                .disabled(running && !streaming)
                .background {
                    if let translationSettings {
                        AskTranslationConfigurationPresenter(model: translationSettings, onConfigured: { provider in
                            if let id = translation.results.first(where: { $0.service.provider == provider })?.id {
                                onAction(.init(kind: .rerun(["retryService": id]), title: "", symbol: ""))
                            }
                        }, onLanguagesReady: {
                            onAction(.init(kind: .rerun(["retryService": "device"]), title: "", symbol: ""))
                        })
                    }
                }
        } else if let output, let emoji = output.emoji {
            EmojiResultsView(output: output, presentation: emoji,
                             contentHeight: Self.emojiHeight(viewportHeight: viewportHeight), onSelect: onSelectItem,
                             onMain: onMain, onAction: onAction)
                .disabled(running)
                .opacity(running ? 0.5 : 1)
        } else if let output, output.applicationGrid {
            AskAppSearchGridView(output: output, viewportHeight: viewportHeight, pending: running,
                                 onSelect: onSelectItem, onMain: onMain)
        } else if let output, output.wordCard == nil, !output.items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                itemList(output, pending: running && !(streaming && output.items.contains { $0.fileHit != nil }),
                         dimmed: running && plan.mode != .live)
                if let note = output.note {
                    Text(note).font(.system(size: 11)).foregroundStyle(StudioTheme.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: Self.noteHeight)
                        .padding(.horizontal, 10).padding(.top, 12)
                }
            }
        } else if let failure, let permission = failure.permission {
            AskPluginPermissionView(permission: permission, message: failure.message, actions: failure.actions, onAction: onAction)
        } else {
            resultCard(plan: plan, output: output, failure: failure, running: running, streaming: streaming)
        }
    }

    private func resultCard(plan: AskPluginPlan, output: AskPluginOutput?, failure: AskPluginFailure?, running: Bool,
                            streaming: Bool) -> some View {
        let reading = output.map(Self.isReadingOutput) ?? false
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if !reading || plan.title != display.title {
                    Text(plan.title).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(StudioTheme.textPrimary).lineLimit(1)
                }
                metaChips(output?.meta ?? plan.meta)
                Spacer(minLength: 8)
                if let output {
                    if let detail = output.detail {
                        Text(detail).font(.system(size: 11)).foregroundStyle(StudioTheme.textTertiary).lineLimit(1)
                    }
                    Text(output.source).font(.system(size: 11))
                        .foregroundStyle(output.sourceIsAI ? AskTheme.accent : StudioTheme.textTertiary)
                        .padding(.horizontal, 6).frame(height: 18)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(AskTheme.separator))
                    headerButtons(output, enabled: !running, streaming: streaming)
                }
            }
            .frame(height: Self.headerHeight)
            .padding(.bottom, 8)
            if let output {
                result(output, running: running, streaming: streaming)
                if let note = output.note {
                    Text(note).font(.system(size: 11)).foregroundStyle(StudioTheme.textTertiary)
                        .frame(height: Self.noteHeight).padding(.top, 6)
                }
                // A list has no button row: the bottom bar says what the chosen row's keys do.
                if output.items.isEmpty {
                    actions(output.actions, enabled: !running)
                }
            } else if let failure {
                Text(failure.message).font(.system(size: 13.5)).foregroundStyle(StudioTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                if failure.retry || !failure.actions.isEmpty {
                    HStack(spacing: 6) {
                        Spacer()
                        ForEach(Array(failure.actions.enumerated()), id: \.offset) { _, action in
                            actionButton(title: action.title, symbol: action.symbol, key: Self.key(action.shortcut),
                                         primary: action.shortcut == .enter) { onAction(action) }
                        }
                        if failure.retry {
                            actionButton(title: L("ask.plugin.action.retry"), symbol: "arrow.clockwise", key: "↩",
                                         primary: true, action: onMain)
                        }
                    }
                    .frame(height: Self.actionsHeight)
                    .padding(.top, 10)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 6).fill(AskTheme.hoverFill).frame(height: 14)
                    RoundedRectangle(cornerRadius: 6).fill(AskTheme.hoverFill).frame(width: Self.textWidth * 0.6, height: 14)
                }
                .frame(height: Self.skeletonHeight, alignment: .top)
                .accessibilityLabel(L("ask.plugin.running"))
            }
        }
        .padding(Self.cardPadding)
        .background(!reading && highlighted ? AskTheme.hoverFill : Color.clear,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            if !reading {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(highlighted ? AskTheme.accent.opacity(0.55) : AskTheme.separator, lineWidth: 1)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.plugin.card")
    }

    /// The result itself: a word card, a list, Markdown, or text (under the original when comparing).
    @ViewBuilder
    private func result(_ output: AskPluginOutput, running: Bool, streaming: Bool) -> some View {
        if let card = output.wordCard {
            AskWordCardView(card: card, language: Self.spokenLanguage(output) ?? "en", dimmed: running,
                            onAction: onAction)
        } else if !output.items.isEmpty {
            itemList(output, pending: running, dimmed: running && shownCard?.plan.mode != .live)
        } else if let image = output.image {
            imageCard(image, dimmed: running)
        } else if output.markdown {
            if display.comparing { original(output) }
            GeometryReader { geometry in
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        VStack(spacing: 0) {
                            AskTranscriptText(text: streaming ? output.body + Self.caret : output.body)
                                // TextKit must wrap at the actual viewport width, rather than
                                // retaining a narrow width from SwiftUI's sizing probes.
                                .frame(width: geometry.size.width, alignment: .leading)
                                .opacity(running && !streaming ? 0.5 : 1)
                            Color.clear.frame(height: 0).id(Self.bodyID)
                        }
                        .frame(width: geometry.size.width, alignment: .leading)
                    }
                    // Long streams keep their newest line in view.
                    .onChange(of: output.body) { _ in if streaming { reader.scrollTo(Self.bodyID, anchor: .bottom) } }
                }
            }
            .frame(height: readingBodyHeight(output))
            .accessibilityIdentifier("ask.plugin.reading.body")
        } else {
            if display.comparing { original(output) }
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    // A streaming result is bright with a caret; an old one waiting for its successor is dim.
                    Text(streaming ? output.body + Self.caret : output.body)
                        .font(Font(Self.bodyFont)).lineSpacing(Self.bodyLineSpacing)
                        .foregroundStyle(running && !streaming ? StudioTheme.textTertiary : StudioTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(Self.bodyID)
                }
                // Long streams keep their newest line in view.
                .onChange(of: output.body) { _ in if streaming { reader.scrollTo(Self.bodyID, anchor: .bottom) } }
            }
            .frame(height: readingBodyHeight(output))
            .accessibilityIdentifier("ask.plugin.reading.body")
        }
    }

    /// The original above the result while comparing (⌘D).
    @ViewBuilder
    private func original(_ output: AskPluginOutput) -> some View {
        ScrollView(.vertical) {
            Text(output.original).font(.system(size: 12.5)).foregroundStyle(StudioTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .frame(height: Self.originalHeight(output.original))
        Rectangle().fill(AskTheme.separator).frame(height: 1).padding(.vertical, 4)
    }

    /// Result rows: icon, title and subtitle; the chosen one says what Return does.
    private func itemList(_ output: AskPluginOutput, pending: Bool, dimmed: Bool) -> some View {
        let visibleHeight = Self.listHeight(output, viewportHeight: viewportHeight)
        let contentHeight = output.items.reduce(CGFloat(0)) { $0 + Self.itemHeight($1) }
            + CGFloat(max(0, output.items.count - 1)) * Self.itemSpacing
        return ScrollViewReader { reader in
            ScrollView(.vertical) {
                // Histories can contain hundreds of images. Build and decode rows only as they enter the viewport.
                LazyVStack(spacing: Self.itemSpacing) {
                    ForEach(Array(output.items.enumerated()), id: \.element.id) { index, item in
                        AskPluginItemRow(item: item, symbol: display.symbol,
                                         selected: index == output.selectedItem,
                                         emphasized: highlighted, height: Self.itemHeight(item)) {
                            guard !pending, onSelectItem(item.id) else { return }
                            onMain()
                        }
                            .modifier(AskLauncherNumberBadge(number:
                                !item.valid || Self.numberedItemCount(display) == nil
                                ? nil : AskLauncherNumberShortcuts.number(
                                    at: output.items[..<index].filter(\.valid).count
                                )))
                            .id(item.id)
                    }
                }
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
            }
            .scrollDisabled(contentHeight <= visibleHeight)
            .onChange(of: output.selected?.id) { id in
                if let id { reader.scrollTo(id) }
            }
        }
        .frame(height: visibleHeight)
        .opacity(dimmed ? 0.5 : 1)
        .allowsHitTesting(!pending)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.plugin.items")
    }

    private func actions(_ actions: [AskPluginAction], enabled: Bool) -> some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            // ⌘E (edit the workflow) works from the keyboard without taking room in the row;
            // the star sits in the header.
            ForEach(Array(actions.filter {
                switch $0.kind {
                case .askAI, .editWorkflow, .toggleStar, .openWordBook, .toggleNote, .openNotes, .openInWindow: false
                default: true
                }
            }.enumerated()),
                    id: \.offset) { _, action in
                actionButton(title: action.title, symbol: action.symbol, key: Self.key(action.shortcut),
                             primary: action.shortcut == .enter) { onAction(action) }
            }
        }
        .frame(height: Self.actionsHeight)
        .padding(.top, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.plugin.actions")
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }

    /// Small buttons beside the source label: the star (⌘S) and the word book or notes (⌘B); for AI
    /// prompts also the window (⌘O). The star and the window already work while the result streams.
    @ViewBuilder
    private func headerButtons(_ output: AskPluginOutput, enabled: Bool, streaming: Bool) -> some View {
        if let window = output.actions.first(where: { $0.kind == .openInWindow }) {
            Button { onAction(window) } label: {
                Image(systemName: "macwindow.on.rectangle").font(.system(size: 11.5))
                    .foregroundStyle(StudioTheme.textSecondary)
                    .frame(width: 22, height: 20)
                    .background(AskTheme.hoverFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(window.title + " ⌘O")
            .accessibilityLabel(window.title)
            .accessibilityIdentifier("ask.plugin.openInWindow")
            .disabled(!enabled && !streaming)
        }
        if let book = output.actions.first(where: Self.opensBook) {
            Button { onAction(book) } label: {
                Image(systemName: book.symbol).font(.system(size: 11.5))
                    .foregroundStyle(StudioTheme.textSecondary)
                    .frame(width: 22, height: 20)
                    .background(AskTheme.hoverFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(book.title + " ⌘B")
            .accessibilityLabel(book.title)
            .accessibilityIdentifier(book.kind == .openNotes(id: nil) ? "ask.plugin.notes" : "ask.plugin.wordBook")
            .disabled(!enabled)
        }
        if let star = output.actions.first(where: Self.stars) {
            let saving = streaming && display.savesNoteWhenDone
            let starred = output.starred == true || saving
            Button { onAction(star) } label: {
                Image(systemName: starred ? "star.fill" : "star").font(.system(size: 12))
                    .foregroundStyle(starred ? Color.yellow : StudioTheme.textSecondary)
                    .opacity(saving ? 0.55 : 1)
                    .frame(width: 22, height: 20)
                    .background(starred ? Color.yellow.opacity(0.16) : AskTheme.hoverFill,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(star.title + " ⌘S")
            .accessibilityLabel(star.title)
            .accessibilityIdentifier("ask.plugin.star")
            .disabled(!enabled && !(streaming && Self.savesNote(star)))
        }
    }

    static func opensBook(_ action: AskPluginAction) -> Bool {
        switch action.kind {
        case .openWordBook, .openNotes: true
        default: false
        }
    }

    static func stars(_ action: AskPluginAction) -> Bool {
        switch action.kind {
        case .toggleStar, .toggleNote: true
        default: false
        }
    }

    static func savesNote(_ action: AskPluginAction) -> Bool {
        if case .toggleNote = action.kind { true } else { false }
    }

    /// The language the result's read-aloud action uses.
    static func spokenLanguage(_ output: AskPluginOutput) -> String? {
        output.actions.lazy.compactMap { action -> String? in
            if case let .speak(_, language) = action.kind { language } else { nil }
        }.first
    }

    static func key(_ shortcut: AskPluginAction.Shortcut?) -> String? {
        switch shortcut {
        case .enter: "↩"
        case .optionEnter: "⌥↩"
        case .commandEnter: "⌘↩"
        case .commandR: "⌘R"
        case .commandD: "⌘D"
        case .commandC: "⌘C"
        case .shiftCommandC: "⇧⌘C"
        case .commandE: "⌘E"
        case .commandS: "⌘S"
        case .commandB: "⌘B"
        case .commandO: "⌘O"
        case .tab: "⇥"
        case nil: nil
        }
    }

    private func actionButton(title: String, symbol: String, key: String?, primary: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).aiSymbolTint(symbol).font(.system(size: 12))
            .foregroundStyle(primary ? AskTheme.accent : StudioTheme.textSecondary)
            .frame(width: 32, height: Self.actionsHeight)
            .background(primary ? AskTheme.accent.opacity(0.16) : AskTheme.hoverFill,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title + (key.map { " " + $0 } ?? ""))
        .accessibilityLabel(title)
    }


}

/// A workflow's image result (`display: image`).
extension AskPluginResultsView {
    /// An image's size in the card: as it is, or scaled down to fit the card's width
    /// and `maximumImageHeight`; never enlarged.
    static func imageSize(_ image: AskPluginImage) -> CGSize {
        let scale = min(1, Double(textWidth) / image.width, Double(maximumImageHeight) / image.height)
        return CGSize(width: max(1, (image.width * scale).rounded()), height: max(1, (image.height * scale).rounded()))
    }

    /// A workflow's image, at its own size or scaled down to fit, centred.
    private func imageCard(_ image: AskPluginImage, dimmed: Bool) -> some View {
        let size = Self.imageSize(image)
        return AskWorkflowImageView(image: image, size: size)
        .frame(maxWidth: .infinity, minHeight: size.height, maxHeight: size.height)
        .opacity(dimmed ? 0.5 : 1)
        .accessibilityElement()
        .accessibilityLabel(image.url.lastPathComponent)
        .accessibilityIdentifier("ask.plugin.image")
    }
}
