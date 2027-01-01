// swiftlint:disable file_length
import AppKit
import SwiftUI

struct AskLauncherView: View {
    @ObservedObject var model: AskConversationModel
    var onDismiss: () -> Void
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var onWindowHeightChange: (CGFloat) -> Void = { _ in }
    /// Moving the panel: a strip along the card's top edge and the bottom bar's empty space.
    var drag: AskWindowDragHandlers?
    var onFilePreview: (AskFileHit?, [AskFileHit], Bool) -> Void = { _, _, _ in }
    @State private var hovering = false
    @State private var showingNumberHints = false
    @State private var shortcutHintsOverride: Bool?
    @Environment(\.colorScheme) private var colorScheme

    private var shortcutHintsEnabled: Bool {
        shortcutHintsOverride ?? !(model.modelLibrary.settings.askHotkey?.containsCommand ?? false)
    }

    private func refreshShortcutHintsAvailability() {
        let enabled = !(model.modelLibrary.settings.askHotkey?.containsCommand ?? false)
        shortcutHintsOverride = enabled
        if !enabled { showingNumberHints = false }
    }

    var body: some View {
        // The panel resizes at most twice per height motion, so this reader no longer
        // evaluates the composer on every frame; the frames in between move only the
        // results' clip (`model.launcherViewport`).
        GeometryReader { geometry in
            AskComposer(model: model, availableHeight: geometry.size.height, launcher: true,
                        onDismiss: onDismiss, onHeightChange: onHeightChange,
                        onWindowHeightChange: onWindowHeightChange, onFilePreview: onFilePreview)
        }
            .padding(AskMetrics.launcherGutter)
            // Pinned to the panel's top edge: SwiftUI draws new results before the panel
            // takes their height, and centred content would shift the editor and its
            // controls up or down for that frame.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .top) { if let drag { grip(drag) } }
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.18)) { hovering = inside }
            }
            .environment(\.askWindowDrag, drag)
            .environment(\.askLauncherNumberHints, showingNumberHints && shortcutHintsEnabled)
            .background(AskLauncherCommandMonitor(enabled: shortcutHintsEnabled) { showingNumberHints = $0 })
            .background(AskLauncherEscapeMonitor())
            .tint(AskTheme.accent)
            .onChange(of: model.launcherDraft) { _ in model.persistDrafts() }
            .onReceive(NotificationCenter.default.publisher(for: .hotkeySettingsDidChange)) { _ in
                refreshShortcutHintsAvailability()
            }
            .popover(item: $model.launcherClipboardPreview) { entry in
                ClipboardPreviewPane(entry: entry, isMissing: entry.contentURLs.contains {
                    !FileManager.default.fileExists(atPath: $0.path)
                })
                    .frame(height: 420)
                    .background(StudioTheme.surface)
                    .preferredColorScheme(colorScheme)
            }
            .onDisappear { model.launcherClipboardPreview = nil }
    }

    /// A strip along the top edge, above the editor's controls, marked by a short
    /// bar while the pointer is over the launcher. Double-click puts it back in the middle.
    /// The strip sits on the card itself: the panel is transparent around the card,
    /// and clicks there fall through to the window below.
    private func grip(_ drag: AskWindowDragHandlers) -> some View {
        AskWindowDragArea(handlers: drag)
            .frame(height: Self.gripHeight)
            .overlay(alignment: .top) {
                if hovering {
                    AskLauncherGripIndicator()
                        .padding(.top, 3)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .help(L("ask.launcher.drag"))
            .accessibilityIdentifier("ask.launcher.grip")
            .padding(.top, AskMetrics.launcherGutter)
            .padding(.horizontal, AskMetrics.launcherCardCorner)
    }

    /// The card's top points, clear of the editor row's controls (they start 14pt down).
    static let gripHeight: CGFloat = 9
}

private struct AskLauncherGripIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        Capsule().fill(StudioTheme.textTertiary)
            .frame(width: 36, height: 4)
            .scaleEffect(x: breathing ? 1.12 : 1, y: 1)
            .opacity(reduceMotion ? 0.5 : (breathing ? 0.65 : 0.4))
            .onAppear { updateBreathing() }
            .onChange(of: reduceMotion) { _ in updateBreathing() }
            .accessibilityHidden(true)
    }

    private func updateBreathing() {
        guard !reduceMotion else { breathing = false; return }
        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
            breathing = true
        }
    }
}

/// Included content sits above the editor; switches and actions sit below it.
/// The launcher and the workspace share the same composer. The launcher reads
/// as a search field: the editor is its first row,
/// and its switches sit in a bottom bar under the results.
struct AskComposer: View {
    @ObservedObject var model: AskConversationModel
    var compact: Bool
    var availableWidth: CGFloat?
    var availableHeight: CGFloat?
    var launcher: Bool
    var onDismiss: () -> Void = {}
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var onWindowHeightChange: (CGFloat) -> Void = { _ in }
    /// Set by the workspace only: the context ring opens and closes the usage
    /// panel. The launcher has no panel, so it also keeps its fixed footer height.
    var onToggleUsage: (() -> Void)?
    var onFilePreview: (AskFileHit?, [AskFileHit], Bool) -> Void
    @ObservedObject private var voice: AskVoiceInput
    /// The local history shown in place of launcher results.
    @ObservedObject private var inputHistory: AskLauncherInputHistoryStore
    /// The launcher's keyword mode (`fy` → translate).
    @ObservedObject private var plugins: AskPluginSession
    @ObservedObject private var launcherMonitor: SystemMonitorLauncherModel
    @ObservedObject private var launcherCalendar: CalendarLauncherModel
    @ObservedObject private var terminalCenter: TerminalSessionCenter
    @ObservedObject private var launcherWorldClock: WorldClockLauncherModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.askGlassMaterialOverride) private var glassOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.askWindowDrag) private var windowDrag
    @Environment(\.interfaceStyle) private var interfaceStyle

    init(model: AskConversationModel, compact: Bool = false, availableWidth: CGFloat? = nil,
         availableHeight: CGFloat? = nil,
         launcher: Bool, onDismiss: @escaping () -> Void = {},
         onHeightChange: @escaping (CGFloat) -> Void = { _ in },
         onWindowHeightChange: @escaping (CGFloat) -> Void = { _ in },
         onToggleUsage: (() -> Void)? = nil,
         onFilePreview: @escaping (AskFileHit?, [AskFileHit], Bool) -> Void = { _, _, _ in }) {
        self.model = model
        self.compact = compact
        self.availableWidth = availableWidth
        self.availableHeight = availableHeight
        self.launcher = launcher
        self.onDismiss = onDismiss
        self.onHeightChange = onHeightChange
        self.onWindowHeightChange = onWindowHeightChange
        self.onToggleUsage = onToggleUsage
        self.onFilePreview = onFilePreview
        self.voice = model.voiceInput
        self.plugins = model.plugins
        self.launcherMonitor = model.systemMonitor
        self.launcherCalendar = model.calendarLauncher
        self.terminalCenter = model.terminalSessionCenter
        self.launcherWorldClock = model.worldClock
        self.inputHistory = model.launcherInputHistory
        self._quickSearch = StateObject(wrappedValue: launcher ? model.quickSearch : AskQuickSearchSession())
        self._voiceShortcut = State(initialValue: model.modelLibrary.settings.activationHotkey)
    }

    private var contextID: String { launcher ? "launcher" : "chat:" + (model.selectedId ?? "new") }
    private var active: Bool { voice.context == contextID && voice.isActive }
    private var listening: Bool { voice.context == contextID && voice.phase == .listening }
    @State private var showingStripPreview = false
    @State private var homeAppsRevision = 0
    /// Files are dragged over the editor or the card.
    @State private var editorDropTargeted = false
    @State private var cardDropTargeted = false
    private var dropTargeted: Bool { editorDropTargeted || cardDropTargeted }
    private var userAttachments: [AskAttachment] { Self.inlineAttachments(draft.wrappedValue) }
    static func inlineAttachments(_ draft: AskDraft) -> [AskAttachment] {
        (draft.attachments ?? []).filter { $0.kind != .folder }
    }
    private var loadingAttachments: Bool { model.isLoadingAttachments(launcher: launcher) }
    @State private var attachmentHeight: CGFloat = 30
    /// Both composers show each included item above the editor.
    private var showsStrip: Bool {
        !userAttachments.isEmpty || loadingAttachments || (!usesContentTiles && !chosenTools.isEmpty)
            || !attachedItems.isEmpty
    }
    /// The workspace shows content as large previews; the launcher and a squeezed
    /// workspace keep one row of chips (GUL-464).
    private var usesContentTiles: Bool { AskComposerLayout.usesContentTiles(launcher: launcher, compact: compact) }
    /// MCP servers remain visible as chips; skill scope lives in the skills menu.
    private var chosenTools: [AskChosenTool] {
        (draft.wrappedValue.mcpServers ?? []).map { AskChosenTool(kind: .mcpServer, name: $0) }
    }
    /// The slash command palette.
    @State private var palette = AskCommandPaletteState()
    @State private var paletteOpen = false
    @State private var slash: AskSlashQuery?
    /// Escape closed the palette for the token starting here; it stays closed until that token goes.
    @State private var dismissedSlash: Int?
    /// Read once when the palette opens; running a command closes it.
    @State private var commandContext: AskCommandContext?
    /// The workspace shows the content that is sent above the editor; the
    /// launcher inspects it from the bottom bar. Selected text has its chip on the
    /// bar in both, so it is not repeated here.
    private var attachedItems: [AskContextItem] {
        guard !launcher else { return [] }
        return AskAttachmentStrip.contentItems(draft: draft.wrappedValue, screenshotState: screenshotState,
                                               capturing: model.capturingScreenshot)
            .filter {
                $0.kind != .selection && ($0.kind != .screenshot || !model.screenshotFeatureDisabled
                    || (draft.wrappedValue.includeScreenshot && draft.wrappedValue.screenshot != nil))
            }
    }
    /// The launcher's captured app, selection and screenshot; nil when nothing was captured.
    private var contextToken: AskLauncherContext.Token? {
        guard launcher else { return nil }
        return AskLauncherContext.token(draft: draft.wrappedValue, screenshotState: screenshotState,
                                        capturing: model.capturingScreenshot,
                                        restored: model.launcherContextRestored,
                                        collapsed: draft.wrappedValue.hasText)
    }
    @StateObject private var screenshotImage = AskContextImageModel()
    private var screenshotSource: String? { draft.wrappedValue.includeScreenshot ? draft.wrappedValue.screenshot : nil }
    private var imageAccess: AskImagePresentationAccess { model.contextImageAccess(launcher: launcher) }
    private var screenshotThumbnail: NSImage? { screenshotImage.displayed(screenshotSource, access: imageAccess) }
    @State private var contextPanelOpen = false
    @State private var editorHeight: CGFloat = 32
    @State private var measuredWidth: CGFloat = 600
    @State private var supplementalHeight: CGFloat = 0
    @State private var cardHeight: CGFloat = 0
    private var layout: AskComposerLayout {
        AskComposerLayout(launcher: launcher, compact: compact, width: availableWidth ?? measuredWidth,
                          availableHeight: availableHeight, paletteOpen: paletteOpen,
                          supplementalHeight: hasSupplementalContent ? max(40, supplementalHeight) : 0)
    }
    private var paletteMaximumHeight: CGFloat? { layout.paletteMaximumHeight(composerHeight: cardHeight) }
    private var compactPalette: Bool {
        !launcher && (layout.usesCompactMetrics
            || AskCommandPaletteView.height(for: palette) > (paletteMaximumHeight ?? .infinity))
    }
    private var paletteHeight: CGFloat {
        AskCommandPaletteView.height(for: palette, compact: compactPalette, maximumHeight: paletteMaximumHeight)
    }
    @State private var voiceShortcut: HotkeyBinding?
    /// Conversations whose queue list is expanded.
    @State private var expandedQueues: Set<String> = []
    private var editingQueued: Bool { !launcher && model.isEditingQueued }

    private var draft: Binding<AskDraft> { launcher ? $model.launcherDraft : $model.draft }
    private var canSend: Bool { launcher ? model.canSendLauncher : model.canSend }
    @Environment(\.askLauncherNumberHints) private var commandHeld
    private var launcherChatFallback: AskLauncherPrimaryAction {
        .chat(draft: model.launcherDraft, canSend: model.canSendLauncher,
              canOpen: model.canOpenChatFromLauncher, loadingAttachments: loadingAttachments)
    }

    private var launcherButtonOpensChat: Bool {
        !model.chatFeatureDisabled && commandHeld && !model.launcherDraft.canSend && !plugins.isActive && !paletteOpen
            && !model.launcherHistoryMode && model.workflowApproval == nil && quickActions == nil
            && !active && !voice.isActive && !model.recordingIsActive()
    }

    private var launcherButtonAction: AskLauncherPrimaryAction {
        launcherButtonOpensChat
            ? .init(mode: .openChat, enabled: model.canOpenChatFromLauncher,
                    disabledReason: L("ask.openChat.wait"))
            : launcherPrimaryAction
    }

    /// Shared by the header, Return and the footer; local actions never depend on AI readiness.
    var launcherPrimaryAction: AskLauncherPrimaryAction {
        let action: AskLauncherPrimaryAction
        if model.launcherHistoryMode, !paletteOpen {
            action = .confirm(L("ask.inputHistory.fill"), enabled: model.highlightedLauncherHistory != nil)
        } else if AskPermissionMode.command(draft.wrappedValue.text).recognized,
                  AskPermissionMode.command(draft.wrappedValue.text).mode != nil || !paletteOpen {
            action = .confirm(L("ask.launcher.action.confirm"))
        } else if paletteOpen {
            action = .confirm(palette.highlightedCommand?.title ?? L("ask.launcher.action.unavailable"),
                              enabled: palette.highlightedCommand?.enabled == true,
                              reason: palette.highlightedCommand?.disabledReason)
        } else if model.workflowApproval != nil {
            action = .confirm(L("ask.workflow.approval.allow"))
        } else if model.isNoteCaptureMode {
            action = .confirm(L(model.noteCapture.actionTitleKey), enabled: model.noteCapture.actionEnabled)
        } else if plugins.keyword?.pluginID == AskQuickAskPlugin.id {
            action = .confirm(L("ask.quickAsk.send"), enabled: model.canSubmitQuickAsk)
        } else if let display = pluginDisplay {
            if display.calendar {
                let calendar = launcherCalendar
                let enabled: Bool
                switch calendar.query {
                case .invalid: enabled = false
                case .search: enabled = calendar.chosenEvent != nil
                default: enabled = true
                }
                let title = calendar.interval != nil ? L("ask.launcher.action.copyResult")
                    : L("ask.quick.action.open")
                action = .confirm(title, enabled: enabled)
            } else if display.worldClock {
                action = .confirm(launcherWorldClock.primaryTitle, enabled: launcherWorldClock.primaryEnabled)
            } else if display.powerControl != nil {
                let rows = model.powerControlRows()
                let row = model.powerControl.selectedIndex(in: rows).map { rows[$0] }
                action = .confirm(row?.title ?? L("ask.launcher.action.unavailable"), enabled: row?.action != nil)
            } else if display.systemMonitor {
                let rows = launcherMonitor.rows(model.systemMonitorWindow.store.snapshot,
                                                filter: draft.wrappedValue.text)
                let title = launcherMonitor.confirming == nil
                    ? L("ask.quick.action.open") : L("ask.quick.action.quit")
                let enabled = launcherMonitor.confirming != nil || launcherMonitor.selected(in: rows) != nil
                action = .confirm(title, enabled: enabled)
            } else if display.systemInfo {
                let info = model.systemInfo
                let rows = info.rows(model.systemInfoStore.snapshot, filter: draft.wrappedValue.text)
                let searching = !draft.wrappedValue.text.trimmingCharacters(in: .whitespaces).isEmpty
                action = .confirm(L("system.info.copy"),
                                  enabled: info.selected(in: rows) != nil || (searching && !rows.isEmpty))
            } else {
                action = .plugin(display, current: launcherPluginInputIsCurrent,
                                 canAskAI: (model.chatFeatureDisabled || model.canOpenChatFromLauncher)
                                     && model.submissionPreflights[true] == nil,
                                 canRunWithoutInput: plugins.plugin?.runsWithoutInput == true && plugins.request == nil)
            }
        } else if showsQuickResults, let results = presentedQuickResults {
            if let panel = quickActions {
                action = .confirm(panel.highlightedAction?.title ?? panel.title,
                                  enabled: panel.highlightedAction != nil && !quickResultsArePending,
                                  reason: L("ask.launcher.action.wait"))
            } else {
                action = .quickResult(results, pending: quickResultsArePending, chat: launcherChatFallback)
            }
        } else if showsLauncherSuggestions, let item = highlightedHomeItem {
            switch item {
            case let .row(row): action = .confirm(row.title)
            case let .chip(chip): action = .confirm(chip.title)
            }
        } else if let chip = highlightedWelcomeChip {
            action = .confirm(chip.title)
        } else if let starter = highlightedContextStarter {
            action = .confirm(starter.title)
        } else if let destination = highlightedNoMatchDestination {
            action = .confirm(destination.title)
        } else {
            action = launcherChatFallback
        }
        guard active || voice.isActive || model.recordingIsActive() else { return action }
        var blocked = action
        blocked.enabled = false
        blocked.disabledReason = L("ask.openChat.wait")
        return blocked
    }

    private var launcherPluginInputIsCurrent: Bool {
        guard plugins.isPlanCurrent, let request = plugins.request, let plugin = plugins.plugin else { return false }
        let text = draft.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let selection = plugin.usesSelectionInput
            ? draft.wrappedValue.sentSelection?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let expected = text.isEmpty ? selection ?? "" : text
        return request.text == expected && request.selection == (selection?.isEmpty == false ? selection : nil)
    }

    @State private var primaryActivationGate = AskLauncherActivationGate()

    private func runLauncherButtonAction() {
        if launcherButtonOpensChat {
            guard launcherButtonAction.enabled, !launcherEditorIsComposing else { return }
            openChat()
        } else {
            runLauncherPrimaryAction()
        }
    }

    private func runLauncherPrimaryAction() {
        if let keyword = plugins.keyword, keyword.pluginID == AskTerminalCommandPlugin.id,
           !active, !launcherEditorIsComposing {
            activateTerminalHint(keyword)
            return
        }
        if model.isNoteCaptureMode {
            guard !launcherEditorIsComposing, !active else { return }
            model.activateNoteCapture()
            return
        }
        if plugins.plugin?.id == AskTranslatePlugin.id, !launcherPluginInputIsCurrent,
           !AskTranslatePlugin.opensWordBook(plugins.keyword?.options ?? [:]) {
            plugins.update(text: draft.wrappedValue.text, selection: draft.wrappedValue.sentSelection,
                           language: AppLocalization.shared.language)
        }
        let action = launcherPrimaryAction
        guard action.enabled, !launcherEditorIsComposing else { return }
        let selection: String
        if model.launcherHistoryMode {
            selection = "history:" + String(describing: model.highlightedLauncherHistory?.id)
        } else if paletteOpen {
            selection = palette.highlightedCommand?.id ?? "palette"
        } else if let panel = quickActions {
            selection = String(describing: panel.target) + ":\(panel.highlighted)"
        } else if showsQuickResults, let results = quickResults {
            selection = results.identity(of: results.highlightedRow)
        } else {
            selection = plugins.output?.selected?.id ?? "home:\(suggestionIndex):\(canvasHighlight ?? -1)"
        }
        // Returning from a preview is a new action even when the same row is selected.
        let revision = plugins.plugin is AskAppleProductivitySearchPlugin ? ":\(plugins.resultGeneration)" : ""
        let target = AskLauncherActivationGate.Target(mode: action.mode, text: draft.wrappedValue.text,
                                                     selection: selection + revision, confirming: quickActions?.confirming == true)
        guard primaryActivationGate.accept(target, now: ProcessInfo.processInfo.systemUptime) else { return }
        if routeCommandKey(.enter) { return }
        if showsLauncherSuggestions, let item = highlightedHomeItem { pick(item); return }
        if let chip = highlightedWelcomeChip { pick(.chip(chip)); return }
        if let starter = highlightedContextStarter { sendContextStarter(starter); return }
        if let destination = highlightedNoMatchDestination { pickNoMatchDestination(destination); return }
        // An active feature owns Return, including when no action can be performed.
        guard !plugins.isActive else { return }
        if action.mode == .openChat { openChat() } else { model.submitLauncher() }
    }

    private var launcherEditorIsComposing: Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? AskComposerTextView.Editor,
              editor.contextID == contextID else { return false }
        return editor.hasMarkedText()
    }
    /// The launcher is the workspace composer summoned by a hotkey: the same
    /// controls and states on a glass card, so it sits on whatever window it floats over.
    private var chrome: AskComposerChrome {
        var value = AskComposerChrome.of(launcher: launcher, style: interfaceStyle)
        if launcher, !interfaceStyle.usesGlass, contrast != .increased {
            value.idleBorder = AskClassic.launcherBorder
        }
        if !launcher, colorScheme == .light {
            value.idleBorder = AskTheme.border
        }
        return value
    }

    /// Both appearances use the style's material, including the workspace composer.
    private var glass: AskGlassMaterial? {
        if !interfaceStyle.usesGlass { return chrome.glass ? .opaque : nil }
        return chrome.glass ? glassOverride ?? AskGlassMaterial.resolve(reduceTransparency: reduceTransparency,
                                                                        style: interfaceStyle) : nil
    }

    private var showsGlassLauncherBar: Bool {
        guard launcher, let glass else { return false }
        return AskGlassBackground.effectiveMaterial(glass, reduceTransparency: reduceTransparency,
            increasedContrast: contrast == .increased).drawsOwnEdge
    }

    private func submit() {
        if launcher { runLauncherPrimaryAction(); return }
        if model.consumeModeCommand(launcher: false) { closePalette(); return }
        model.submitDraft()
    }
    @State private var suggestionIndex = 0
    /// The highlight in the welcome chips, the context starters or the no-match
    /// destinations; nil leaves Return with the editor.
    @State private var canvasHighlight: Int?
    /// A starter put in the editor reads as a question, not as a keyword its first word
    /// may spell ("Summarize …"), until the user edits that word.
    @State private var plainTextLead: String?
    /// A local answer for the launcher's text, such as a calculation.
    @State private var searchVisible = false
    @StateObject private var quickSearch: AskQuickSearchSession
    private var quickResults: AskQuickResults? {
        get { quickSearch.results }
        nonmutating set { quickSearch.results = newValue }
    }
    private var presentedQuickResults: AskQuickResults? { quickSearch.presentation }
    private var quickResultsArePending: Bool {
        quickSearch.pendingResults != nil || !quickSearch.isCurrent(text: draft.wrappedValue.text)
            || presentedQuickResults?.stale == true
    }
    /// The tallest the quick results have been since they appeared. The list keeps
    /// that height while typing, so the panel does not shrink and grow with every
    /// keystroke as matches come and go; it resets when the results go away and
    /// settles to the rows once typing pauses (`AskLauncherHeightReserve`).
    @State private var quickReserve: CGFloat = 0
    /// Settles the kept heights once typing pauses.
    @State private var reserveSettle: Task<Void, Never>?
    /// The last committed native input, shared by the launcher's search channels.
    @State private var searchInputTrace: SemanticSearchTrace?
    /// The highlighted result's actions, open after → or a context click.
    @State private var quickActions: AskQuickActionPanel?
    /// Quick results show while the launcher's text is all there is to send:
    /// quotes, files or chosen tools mean the text is written for the AI.
    private var showsQuickResults: Bool {
        guard launcher, quickSearch.isVisible,
              presentedQuickResults != nil, !paletteOpen, !model.launcherHistoryMode,
              pluginDisplay == nil else { return false }
        let value = draft.wrappedValue
        return (value.references ?? []).isEmpty && (value.attachments ?? []).isEmpty
            && (value.skills ?? []).isEmpty && (value.mcpServers ?? []).isEmpty
    }

    /// Writes state only when the results change: the workspace composer and
    /// ordinary questions must not re-render on every keystroke for this.
    private func refreshQuickResults(resetActions: Bool = true) {
        SemanticSearchTrace.$current.withValue(SemanticSearchTrace.current ?? searchInputTrace) {
            refreshQuickResultsBody(resetActions: resetActions)
        }
    }

    private func refreshQuickResultsBody(resetActions: Bool) {
        guard launcher, searchVisible, quickSearch.isVisible else { return }
        if model.launcherHistoryMode { quickSearch.cancel(); quickResults = nil; return }
        if refreshPlugins() { quickSearch.cancel(); quickResults = nil; return }
        let sources = AskQuickResults.Sources(apps: model.quickAppsEnabled ? model.appIndex : nil,
                                              files: model.quickFilesEnabled ? model.fileIndex : nil,
                                              settings: model.launcherSearchSettings,
                                              entries: model.typingLauncherSearchEntries(
                                                  language: AppLocalization.shared.language),
                                              browsers: model.browserSearch, browserSettings: model.browserSearchSettings,
                                              semantic: model.fileContentSearch)
        if resetActions { quickActions = nil }
        quickSearch.update(text: draft.wrappedValue.text,
                           chinese: AppLocalization.shared.language == .simplifiedChinese,
                           calculator: model.quickCalculatorEnabled,
                           numberConversions: model.quickNumberConversionsEnabled, sources: sources)
    }

    private func refreshSearchIndex(resetActions: Bool = false) {
        guard launcher, searchVisible, quickSearch.isVisible else { return }
        if AskFileSearchPlugin.showsFileResults(for: plugins.keyword?.pluginID)
            || [AskBrowserSearchPlugin.tabsID, AskBrowserSearchPlugin.bookmarksID]
                .contains(plugins.keyword?.pluginID ?? "") {
            plugins.refreshLiveResults(text: draft.wrappedValue.text, selection: draft.wrappedValue.sentSelection,
                                       language: AppLocalization.shared.language)
        } else {
            refreshQuickResults(resetActions: resetActions)
        }
    }

    private func updateFilePreview() {
        guard launcher else { return }
        if AskFileSearchPlugin.showsFileResults(for: plugins.keyword?.pluginID), let display = pluginDisplay {
            let output = display.output ?? display.partial
            let hit = output?.selected?.fileHit
            let files = output?.items.compactMap(\.fileHit) ?? []
            let neighbours = hit.flatMap { selected in files.firstIndex { $0.path == selected.path } }.map { index in
                [index - 1, index + 1].compactMap { files.indices.contains($0) ? files[$0] : nil }
            } ?? []
            onFilePreview(hit, neighbours, files.isEmpty)
            return
        }
        // Pending rows preserve the previous selection while the new query runs.
        if showsQuickResults, quickResultsArePending { return }
        guard showsQuickResults, let results = quickResults else {
            onFilePreview(nil, [], true); return
        }
        let hit = results.file(at: results.highlightedRow)
        var neighbours: [AskFileHit] = []
        if let hit, let index = results.files.firstIndex(of: hit) {
            neighbours = [index - 1, index + 1].compactMap { results.files.indices.contains($0) ? results.files[$0] : nil }
        }
        onFilePreview(hit, neighbours, results.rows.isEmpty)
    }

    private func quickResultsChanged() {
        updateFilePreview()
        let next = presentedQuickResults
        let reserve = AskLauncherHeightReserve.holding(quickReserve, content: next.map { AskQuickResultsView.height(for: $0) } ?? 0)
        if reserve != quickReserve { quickReserve = reserve }
        reportHeight()
        scheduleReserveSettle()
    }

    /// Once typing pauses, the space kept below shorter results goes away.
    private func scheduleReserveSettle() {
        guard launcher else { return }
        reserveSettle?.cancel()
        reserveSettle = Task { @MainActor in
            try? await Task.sleep(for: AskLauncherHeightReserve.settleDelay)
            guard !Task.isCancelled else { return }
            settleReserves()
        }
    }

    /// Publish the settled height immediately; the window controller animates
    /// the panel and its viewport together. Recording keeps its panel's height.
    private func settleReserves() {
        guard !active, !quickSearch.isSearching else { return }
        let quick = AskLauncherHeightReserve.settled(quickReserve,
                                                     content: quickResults.map(AskQuickResultsView.height(for:)) ?? 0)
        let plugin = AskLauncherHeightReserve.settled(pluginReserve,
                                                      content: pluginDisplay.map(AskPluginResultsView.height(for:)) ?? 0)
        guard quick != quickReserve || plugin != pluginReserve else { return }
        quickReserve = quick; pluginReserve = plugin
        reportHeight()
    }

    /// Copies a quick result, closing the launcher when asked to, opens an
    /// application or file, or sends the text to the AI.
    private func runQuickResult(_ row: AskQuickResults.Row, close: Bool) {
        guard quickSearch.pendingResults == nil,
              quickSearch.isCurrent(text: draft.wrappedValue.text), let results = quickResults else { return }
        quickActions = nil
        switch row {
        case let .feature(index):
            guard results.features.indices.contains(index) else { return }
            let entry = results.features[index]
            if model.enterLauncherSearchEntry(entry, run: close) == .close { onDismiss() }
            pluginHighlight = 0
            pluginReserve = 0
            return
        case .askAI: model.submitLauncher(); return
        case .showAllFiles: showAllFiles(); return
        case .app, .pane:
            if let app = results.app(at: row) {
                model.openQuickApp(app)
                onDismiss()
            }
            return
        case .file:
            if let file = results.file(at: row) { runFileAction(.open, file) }
            return
        case let .browser(index):
            guard results.browserEntries.indices.contains(index) else { return }
            let item = results.browserEntries[index].item(settings: model.browserSearchSettings)
            if let action = item.actions.first { performPluginAction(action) }
            return
        case .calculation, .format: break
        }
        guard results.isEnabled(row), let value = results.value(of: row) else { return }
        AskQuickResults.copy(value)
        model.featureAnalytics.event(.launcher, "action_executed", properties: ["entry_point": "launcher", "result_type": "calculation"])
        model.recordLauncherInput(destination: .calculation, label: "= " + value)
        if close {
            model.finishQuickResult()
            onDismiss()
        }
    }

    /// File mode with the same text: every file that matches, with filters.
    private func showAllFiles() {
        guard let keyword = plugins.availableKeywords.first(where: { $0.enabled && $0.pluginID == AskFileSearchPlugin.id })
        else { return }
        draft.wrappedValue.text = keyword.keyword + " " + draft.wrappedValue.text
    }

    /// Carries out an action on a found file; closes the launcher unless it says otherwise.
    private func runFileAction(_ action: AskQuickAction, _ file: AskFileHit) {
        switch model.performQuickFileAction(action, file) {
        case .close:
            if AskFileSearchPlugin.showsFileResults(for: plugins.plugin?.id) { model.finishPluginResult() }
            onDismiss()
        case .stay: break
        case let .panel(panel):
            quickActions = panel
        case let .text(text): draft.wrappedValue.text = text
        case let .preview(hit):
            quickActions = nil
            AskQuickLook.shared.close()
            onFilePreview(hit, [], false)
        }
    }

    private func runAppAction(_ action: AskQuickAction, _ app: AskAppEntry) {
        if model.performQuickAppAction(action, app) == .close { onDismiss() }
    }

    /// Runs the action chosen in the panel, asking again before moving to the trash.
    private func runPanelAction(_ action: AskQuickAction) {
        guard var panel = quickActions else { return }
        if case let .file(file) = panel.target {
            if AskFileSearchPlugin.showsFileResults(for: plugins.plugin?.id) {
                guard model.selectedPluginFile == file else { quickActions = nil; return }
            } else {
                guard !quickResultsArePending, quickSearch.isCurrent(text: draft.wrappedValue.text),
                      quickResults?.file(at: quickResults?.highlightedRow ?? .askAI) == file else {
                    quickActions = nil; return
                }
            }
        }
        if action == .trash, !panel.confirming {
            panel.highlighted = panel.actions.firstIndex(of: .trash) ?? panel.highlighted
            panel.confirming = true
            quickActions = panel
            return
        }
        switch panel.target {
        case let .app(app): quickActions = nil; runAppAction(action, app)
        case let .file(file): runFileAction(action, file)
        }
    }

    /// Opens the actions of the highlighted row; false when it has none.
    private func openQuickActions(_ results: AskQuickResults) -> Bool {
        let row = results.highlightedRow
        let target: AskQuickActionPanel.Target
        if let file = results.file(at: row) {
            target = .file(file)
        } else if let app = results.app(at: row) {
            target = .app(app)
        } else {
            return false
        }
        guard let panel = AskQuickActionPanel.make(for: target) else { return false }
        quickActions = panel
        return true
    }

    /// Selects the clicked file by path, so a search update cannot redirect its actions.
    private func showQuickFileActions(_ file: AskFileHit) {
        guard showsQuickResults, !active, !quickResultsArePending, var results = quickResults,
              let fileIndex = results.files.firstIndex(where: { $0.path == file.path }),
              let rowIndex = results.rows.firstIndex(of: .file(fileIndex)) else { return }
        results.highlight(rowIndex)
        quickResults = results
        _ = openQuickActions(results)
    }

    /// The panel has the keys while it is open: arrows choose, Return runs, ← and esc close.
    private func quickActionsKey(_ key: AskCommandKey) -> Bool {
        guard var panel = quickActions else { return false }
        switch key {
        case .up, .down:
            panel.move(key == .up ? -1 : 1)
            quickActions = panel
        case .enter:
            if let action = panel.highlightedAction { runPanelAction(action) }
        case .escape:
            quickActions = nil
        default:
            return false
        }
        return true
    }

    /// Return runs the highlighted row (copy, or open an application or file), ⌘Return
    /// asks the AI, Tab writes a calculation's result into the editor to keep
    /// calculating, the arrows move, → opens a found item's actions, and the
    /// actions' own shortcuts work on the highlighted file.
    private func quickResultsKey(_ key: AskCommandKey) -> Bool {
        guard showsQuickResults, !active, var results = quickResults else { return false }
        // Retained rows are a visual placeholder, never a shortcut target.
        if quickResultsArePending {
            switch key {
            case .commandEnter: model.submitLauncher(); return true
            case .escape, .commandO, .commandC, .commandZ, .shiftTab,
                 .commandD, .commandE, .commandS, .commandB, .commandDelete, .optionCommandDelete,
                 .left, .commandLeft, .commandRight, .commandT, .commandN, .optionCommandN: return false
            default: return true
            }
        }
        if quickActionsKey(key) { return true }
        let file = results.file(at: results.highlightedRow)
        let app = results.app(at: results.highlightedRow)
        if AskQuickLook.shared.isVisible, key == .escape || key == .commandY {
            AskQuickLook.shared.close()
            return true
        }
        switch key {
        case .up, .down:
            results.move(key == .up ? -1 : 1)
            quickResults = results
        case let .number(number):
            guard quickActions == nil, results.listRows.indices.contains(number - 1) else { return false }
            let row = results.rows[number - 1]
            guard results.isEnabled(row) else { return true }
            self.quickResults?.highlight(number - 1)
            runQuickResult(row, close: true)
        case .enter:
            runQuickResult(results.highlightedRow, close: true)
        case .commandEnter:
            model.submitLauncher()
        case .tab:
            if case .feature = results.highlightedRow {
                runQuickResult(results.highlightedRow, close: false)
                return true
            }
            guard let value = results.value(of: .calculation), !results.stale else { return false }
            draft.wrappedValue.text = value
        case .right:
            return openQuickActions(results)
        case .commandDown:
            guard results.moreFiles || !results.files.isEmpty else { return false }
            showAllFiles()
        case .commandY:
            guard let file, file.kind != .folder else { return false }
            runFileAction(.quickLook, file)
        case .commandR:
            if let file { runFileAction(.reveal, file) } else if let app { runAppAction(.reveal, app) } else { return false }
        case .shiftCommandC:
            if let file { runFileAction(.copyPath, file) } else if let app { runAppAction(.copyPath, app) } else { return false }
        case .optionCommandC:
            guard let file, file.kind != .folder else { return false }
            runFileAction(.copyFile, file)
        case .shiftCommandEnter:
            guard let file else { return false }
            runFileAction(.askAI, file)
        case .optionEnter:
            guard let file, file.kind != .folder else { return false }
            runFileAction(.openWith, file)
        case .commandC:
            guard case let .browser(index) = results.highlightedRow, results.browserEntries.indices.contains(index) else { return false }
            AskQuickResults.copy(results.browserEntries[index].url)
        case .escape, .shiftTab, .commandD, .commandE, .commandZ, .commandS, .commandB, .commandO,
             .commandDelete, .optionCommandDelete, .left, .commandLeft, .commandRight, .commandT, .commandN, .optionCommandN,
             .optionUp, .optionDown, .optionLeft, .optionRight:
            return false
        }
        return true
    }
    // MARK: - Keyword plugins

    /// Return targets the plugin (0) or defaults to the header's AI action (1).
    @State private var pluginHighlight = 0
    /// Like `quickReserve`: the tallest the plugin's results have been in this keyword mode.
    @State private var pluginReserve: CGFloat = 0

    /// The keyword mode's results, or nil outside it.
    private var pluginDisplay: AskPluginDisplay? {
        guard launcher else { return nil }
        if let plugin = plugins.plugin {
            let availability = model.modelLibrary.settings.featureAvailability
            let filteredOutput = plugins.output.map { $0.filteringActions(availability.permitsLauncherAction) }
            let phase: AskPluginSession.Phase = switch plugins.phase {
            case let .done(plan, output):
                .done(plan, filteredOutput ?? output)
            case let .failed(plan, failure):
                .failed(plan, failure.filteringActions(availability.permitsLauncherAction))
            default:
                plugins.phase
            }
            let asks = AskPluginDisplay.offersAskAI(question: draft.wrappedValue.text,
                                                    selection: draft.wrappedValue.sentSelection,
                                                    usesSelection: plugin.usesSelectionInput, output: filteredOutput)
            return AskPluginDisplay(hint: nil, title: plugins.activeTitle ?? plugin.title, symbol: plugin.symbol,
                                    optionName: plugin.optionName,
                                    phase: model.terminalCommandSending && plugin.id == AskTerminalCommandPlugin.id
                                        ? plugins.plan.map { .running($0) } ?? phase : phase,
                                    previous: plugins.previous.map { $0.filteringActions(availability.permitsLauncherAction) },
                                    partial: plugins.partial.map { $0.filteringActions(availability.permitsLauncherAction) },
                                    comparing: plugins.comparing, highlighted: asks ? pluginHighlight : 0,
                                    offersAskAI: asks && ![AskKillAppPlugin.id, AskSystemMonitorPlugin.id,
                                                          AskSystemInfoPlugin.id, AskEmojiPlugin.id,
                                                          AskCalendarPlugin.id, AskWorldClockPlugin.id, AskQuickAskPlugin.id,
                                                          AskTerminalCommandPlugin.id,
                                                          AskNoteCapturePlugin.id].contains(plugin.id)
                                        && AskSystemCommand(pluginID: plugin.id)?.isPowerControl != true,
                                    savesNoteWhenDone: plugins.savesNoteWhenDone,
                                    systemMonitor: plugin.id == AskSystemMonitorPlugin.id,
                                    systemInfo: plugin.id == AskSystemInfoPlugin.id,
                                    calendar: plugin.id == AskCalendarPlugin.id,
                                    worldClock: plugin.id == AskWorldClockPlugin.id,
                                    powerControl: AskSystemCommand(pluginID: plugin.id)
                                        .flatMap { $0.isPowerControl ? $0 : nil },
                                    translation: plugin.id == AskTranslatePlugin.id
                                        && !AskTranslatePlugin.opensWordBook(plugins.keyword?.options ?? [:])
                                        && plugins.request?.text.isEmpty == false)
        }
        if quickSearch.presentation?.features.isEmpty != false,
           let hint = plugins.hint, let plugin = plugins.plugin(for: hint) {
            return AskPluginDisplay(hint: hint, title: plugin.title(for: hint), symbol: plugin.symbol, phase: .waiting,
                                    highlighted: pluginHighlight, offersAskAI: ![
                                        AskTerminalCommandPlugin.id, AskNoteCapturePlugin.id].contains(plugin.id))
        }
        return nil
    }

    /// Keyword mode takes the launcher's text first. True when it handled it:
    /// a keyword became a chip (the editor now holds only its argument) or is active.
    private func refreshPlugins() -> Bool {
        let text = draft.wrappedValue.text
        let previousHint = plugins.hint
        if let lead = plainTextLead, !text.hasPrefix(lead) { plainTextLead = nil }
        if plainTextLead == nil, let argument = plugins.detect(in: text) {
            if plugins.keyword?.pluginID == AskQuickAskPlugin.id, model.quickAsk?.handedOff == true { model.quickAsk = nil }
            pluginHighlight = 0
            pluginReserve = 0
            draft.wrappedValue.text = model.noteCaptureInput(argument)
            return true
        }
        if plugins.isActive {
            if plugins.keyword?.pluginID == AskQuickAskPlugin.id, model.quickAsk?.handedOff == true { model.quickAsk = nil }
            plugins.update(text: text, selection: draft.wrappedValue.sentSelection, language: AppLocalization.shared.language)
            if quickResults != nil { quickResults = nil; quickReserve = 0 }
            reportHeight()
            return true
        }
        // Local entry points default to their feature; text-processing hints default to Ask AI.
        if let hint = plugins.hint, hint != previousHint { pluginHighlight = plugins.plugin(for: hint)?.entersOnReturn == true ? 0 : 1 }
        return false
    }

    /// Navigation and capture open on selection; input-driven hints keep completion behavior.
    private func acceptPluginHint(run: Bool = false) -> Bool {
        if let keyword = plugins.hint, model.launcherOpensOnSelection(keyword),
           let outcome = model.activateLauncherKeyword(keyword) {
            if outcome == .close { onDismiss() }
            return true
        }
        let enteredWorkflow = run && plugins.hint.map { model.enterLauncherWorkflow($0, run: true) } == true
        guard enteredWorkflow || plugins.acceptHint() else { return false }
        pluginHighlight = 0
        pluginReserve = 0
        draft.wrappedValue.text = model.noteCaptureInput("")
        return true
    }

    /// Return on the plugin's row: run it (or do what its plan offers, like opening
    /// a search), or use its result.
    private func runPluginMain() {
        if model.isNoteCaptureMode { model.activateNoteCapture(); return }
        if plugins.keyword?.pluginID == AskQuickAskPlugin.id { model.submitQuickAsk(); return }
        if AskFileSearchPlugin.showsFileResults(for: plugins.keyword?.pluginID), plugins.isPlanCurrent,
           let action = plugins.currentOutput?.action(for: .enter) {
            performPluginAction(action); return
        }
        if pluginDisplay?.hint?.pluginID == AskSettingsPlugin.id || plugins.keyword?.pluginID == AskSettingsPlugin.id {
            performPluginAction(.init(kind: .openSettings, title: "", symbol: ""))
            return
        }
        if pluginDisplay?.hint?.pluginID == AskHelpPlugin.id || plugins.keyword?.pluginID == AskHelpPlugin.id {
            let query = plugins.keyword == nil ? "" : draft.wrappedValue.text
            performPluginAction(.init(kind: .openHelp(query: query.trimmingCharacters(in: .whitespacesAndNewlines)),
                                      title: "", symbol: ""))
            return
        }
        if pluginDisplay?.hint?.pluginID == AskOpenChatPlugin.id || plugins.keyword?.pluginID == AskOpenChatPlugin.id {
            openChat()
            return
        }
        // `jt` (or `ocr`, `jtai`) alone starts at once instead of entering the keyword first.
        if let hint = pluginDisplay?.hint, AskScreenshotPlugin.startsCapture(hint) {
            performPluginAction(.init(kind: AskScreenshotPlugin.captureKind(for: hint), title: "", symbol: ""))
            return
        }
        if pluginDisplay?.hint?.pluginID == AskTerminalCommandPlugin.id {
            if acceptPluginHint(), let keyword = plugins.keyword { activateTerminalHint(keyword) }
            return
        }
        if pluginDisplay?.hint != nil { _ = acceptPluginHint(run: true); return }
        if plugins.currentOutput?.translation?.submitted == false, plugins.run() { return }
        if plugins.plugin?.id == AskTranslatePlugin.id, !plugins.isPlanCurrent, plugins.run() { return }
        if plugins.plugin?.id == AskTranslatePlugin.id, plugins.isRunning, plugins.run() { return }
        if plugins.isRunning, plugins.isPlanCurrent, let output = plugins.currentOutput,
           output.translation?.submitted == true, let action = output.action(for: .enter) {
            performPluginAction(action)
            return
        }
        switch plugins.phase {
        case let .ready(plan):
            // A plan that acts (open a search) must be for the text as typed; it lands within moments.
            if let action = plan.action(for: .enter) {
                if plugins.isPlanCurrent { performPluginAction(action) }
            } else {
                plugins.run()
            }
        case let .failed(_, failure):
            if let action = failure.action(for: .enter) { performPluginAction(action) } else if failure.retry { plugins.run() }
        case let .done(_, output):
            if plugins.isPlanCurrent, let action = output.action(for: .enter) { performPluginAction(action) }
        case let .running(plan):
            // A plan that acts (`dict` opening the word book) need not wait for its preview.
            if let action = plan.action(for: .enter), plugins.isPlanCurrent { performPluginAction(action) }
        case .waiting:
            plugins.update(text: draft.wrappedValue.text, selection: draft.wrappedValue.sentSelection,
                           language: AppLocalization.shared.language, runWhenPlanned: true)
        }
    }

    private func performPluginAction(_ action: AskPluginAction) {
        if case let .terminalCommand(request) = action.kind {
            model.submitTerminalCommand(request, completed: onDismiss)
            return
        }
        if case .fileAction = action.kind {
            guard let outcome = model.performPluginFileAction(action) else { return }
            switch outcome {
            case .close: model.finishPluginResult(); onDismiss()
            case let .panel(panel): quickActions = panel
            case let .preview(hit):
                quickActions = nil; AskQuickLook.shared.close(); onFilePreview(hit, [], false)
            case .stay, .text: break
            }
            return
        }
        if case let .pasteClipboard(id) = action.kind {
            if model.applyLauncherClipboard(id: id, paste: true, completed: onDismiss) == .close { onDismiss() }
            return
        }
        if case let .copyImage(url) = action.kind {
            model.copyWorkflowImage(url, completed: onDismiss)
            return
        }
        if case .enterKeyword = action.kind { pluginHighlight = 0; pluginReserve = 0 }
        if case let .focusBrowserTab(target) = action.kind {
            Task {
                if await model.focusBrowserTab(target) { onDismiss() }
                else { refreshSearchIndex() }
            }
            return
        }
        if case let .openNote(id) = action.kind {
            model.performNotebookAction {
                if await model.openNoteInWindow(id) { onDismiss() }
            }
            return
        }
        if model.performPluginAction(action) == .close { onDismiss() }
    }

    private func askAIFromPlugin() {
        if let action = plugins.output?.askAIAction ?? plugins.failure?.askAIAction {
            performPluginAction(action)
        } else {
            model.askAIFromPlugin()
        }
    }

    private func pluginShortcutAction(_ output: AskPluginOutput?, shortcut: AskPluginAction.Shortcut) -> AskPluginAction? {
        if let action = output?.action(for: shortcut) ?? plugins.failure?.action(for: shortcut) { return action }
        guard model.isTerminalCommandMode, plugins.isPlanCurrent else { return nil }
        return plugins.plan?.action(for: shortcut)
    }

    /// Keys in keyword mode, see `docs/design/ask-launcher-keyword-plugins.md` §5.5.
    private func pluginKey(_ key: AskCommandKey) -> Bool {
        guard launcher, !active, let display = pluginDisplay else { return false }
        if quickActionsKey(key) { return true }
        if display.systemMonitor, let handled = systemMonitorKey(key) { return handled }
        if display.systemInfo, let handled = systemInfoKey(key) { return handled }
        if display.calendar { return calendarKey(key) }
        if display.worldClock { return worldClockKey(key) }
        if display.powerControl != nil, let handled = powerControlKey(key) { return handled }
        let selection = draft.wrappedValue.sentSelection, text = draft.wrappedValue.text
        let language = AppLocalization.shared.language
        if display.hint != nil {
            switch key {
            case .up, .down: pluginHighlight = 0
            case .tab: return acceptPluginHint()
            case .enter: if pluginHighlight == 0 { runPluginMain(); return true } else { return false }
            default: return false
            }
            return true
        }
        if model.isNoteCaptureMode { return model.noteCaptureKey(key) }
        if plugins.keyword?.pluginID == AskQuickAskPlugin.id {
            switch key {
            case .enter, .commandEnter: model.submitQuickAsk(); return true
            case .commandO:
                guard !model.chatFeatureDisabled else { return false }
                Task { await model.openQuickAskInChat() }; return true
            default: return false
            }
        }
        if plugins.plugin?.id == AskEmojiPlugin.id, !plugins.isPlanCurrent { return true }
        switch key {
        case .up, .down: movePluginHighlight(key == .up ? -1 : 1)
        case let .number(number):
            if let translation = plugins.currentOutput?.translation {
                guard plugins.isPlanCurrent, number >= 1, number <= translation.results.count else { return true }
                if let text = translation.results[number - 1].completedText { performPluginAction(AskTranslatePlugin.copyAction(text)) }
                return true
            }
            guard let count = AskPluginResultsView.numberedItemCount(display) else { return false }
            guard number <= count else { return false }
            pluginHighlight = 0
            guard plugins.selectItem(number - 1) else { return true }
            runPluginMain()
        case .tab:
            // ⇥ on a row that completes goes one level deeper; elsewhere it changes the option.
            if let completion = plugins.output?.selected?.autocomplete {
                performPluginAction(AskPluginAction(kind: .runWith(completion), title: "", symbol: "", shortcut: nil))
            } else if plugins.plugin?.optionName == nil, let action = plugins.output?.action(for: .tab) {
                performPluginAction(action)
            } else {
                _ = plugins.cycle(1, selection: selection, text: text, language: language)
            }
        case .shiftTab: _ = plugins.cycle(-1, selection: selection, text: text, language: language)
        case .enter: if display.asksAI { askAIFromPlugin() } else { runPluginMain() }
        case .commandEnter:
            if model.isTerminalCommandMode {
                if let action = pluginShortcutAction(nil, shortcut: .commandEnter) { performPluginAction(action) }
            } else if display.offersAskAI || plugins.failure?.askAIAction != nil { askAIFromPlugin() }
        case .optionEnter, .commandR, .commandD, .shiftCommandC, .commandS, .commandB, .commandO:
            let shortcut: AskPluginAction.Shortcut = switch key {
            case .optionEnter: .optionEnter
            case .commandR: .commandR
            case .commandD: .commandD
            case .commandS: .commandS
            case .commandB: .commandB
            case .commandO: .commandO
            default: .shiftCommandC
            }
            // A result still streaming can already be saved (⌘S) or moved to a window (⌘O).
            let usesPartial = plugins.currentOutput?.translation != nil && shortcut != .commandR
            let offering = usesPartial || [.commandS, .commandO].contains(key) ? plugins.currentOutput : plugins.output
            // ⇧⌘C, ⌘S, ⌘B and ⌘O fall through to the editor when the result offers nothing for them.
            guard let action = pluginShortcutAction(offering, shortcut: shortcut) else {
                return ![.shiftCommandC, .commandS, .commandB, .commandO].contains(key)
            }
            // ⇧⌘C copies and stays, like ⌘C.
            if shortcut == .shiftCommandC, case let .copy(text) = action.kind { model.copyPluginText(text) } else { performPluginAction(action) }
        case .commandE:
            let offered: AskPluginAction?
            switch plugins.phase {
            case let .done(_, output): offered = output.action(for: .commandE)
            case let .failed(_, failure): offered = failure.action(for: .commandE)
            default: offered = nil
            }
            guard let offered else { return false }
            performPluginAction(offered)
        case .commandC:
            if plugins.isPlanCurrent, plugins.currentOutput?.translation != nil,
               let action = plugins.currentOutput?.action(for: .commandC), case let .copy(text) = action.kind {
                model.copyPluginText(text)
                return true
            }
            // With nothing selected in the editor, ⌘C copies the result (or a search's link) and stays.
            let offered: AskPluginAction?
            switch plugins.phase {
            case let .ready(plan): offered = plugins.isPlanCurrent ? plan.action(for: .commandC) : nil
            case let .done(_, output): offered = output.action(for: .commandC)
            case let .failed(_, failure): offered = failure.action(for: .commandC)
            default: offered = nil
            }
            guard let action = offered else { return false }
            if case let .copy(text) = action.kind { model.copyPluginText(text) } else { performPluginAction(action) }
        case .commandZ: return model.undoWorkflowCopy()
        // Esc steps back through the launcher's layers in `escapeKey`.
        case .escape: return false
        case .commandY:
            // A list of files (file mode) previews the chosen one.
            if let hit = model.selectedPluginFile { runFileAction(.quickLook, hit); return true }
            if AskFileSearchPlugin.showsFileResults(for: plugins.plugin?.id) { return true }
            guard case let .fileIcon(url)? = plugins.output?.selected?.icon else { return false }
            AskQuickLook.shared.toggle(url)
        case .right:
            guard let hit = model.selectedPluginFile, hit.hasLocationEvidence,
                  let panel = AskQuickActionPanel.make(for: .file(hit)) else { return false }
            quickActions = panel
        case .shiftCommandEnter:
            // Ask the AI about the chosen file: it becomes an attachment of a new question.
            guard case let .fileIcon(url)? = plugins.output?.selected?.icon else { return false }
            model.attachFileToLauncher(url)
        case .left, .commandLeft, .commandRight, .commandT, .commandN, .optionCommandN,
             .optionUp, .optionDown, .optionLeft, .optionRight,
             .optionCommandC, .commandDown, .commandDelete, .optionCommandDelete: return false
        }
        return true
    }

    private func performCalendarEffect(_ effect: CalendarEffect) {
        if model.performCalendarEffect(effect) == .close {
            onDismiss()
        }
    }

    private func calendarKey(_ key: AskCommandKey) -> Bool {
        let effect = model.calendarLauncher.handle(key, inputEmpty: draft.wrappedValue.text.isEmpty)
        guard effect != .unhandled else { return false }
        performCalendarEffect(effect)
        return true
    }

    private func performWorldClockEffect(_ effect: WorldClockEffect) {
        if model.performWorldClockEffect(effect) == .close {
            onDismiss()
        }
    }

    private func worldClockKey(_ key: AskCommandKey) -> Bool {
        let effect = model.worldClock.handle(key, inputEmpty: draft.wrappedValue.text.isEmpty)
        guard effect != .unhandled else { return false }
        performWorldClockEffect(effect)
        return true
    }

    private func moveLauncherHorizontal(_ delta: Int) -> Bool {
        if moveAppSearchSelection(delta, horizontal: true) { return true }
        if pluginDisplay?.calendar == true {
            return calendarKey(delta < 0 ? .left : .right)
        }
        if pluginDisplay?.worldClock == true {
            return worldClockKey(delta < 0 ? .left : .right)
        }
        return moveEmojiSelection(delta)
    }

    /// Keys for the system monitor (`top`); nil leaves the key to keyword mode's usual handling.
    private func systemMonitorKey(_ key: AskCommandKey) -> Bool? {
        let mapped: SystemMonitorKey
        switch key {
        case .up: mapped = .up
        case .down: mapped = .down
        case .enter: mapped = .enter
        case .tab: mapped = .tab
        case .shiftTab: mapped = .shiftTab
        case .escape: mapped = .escape
        case let .number(number): mapped = .number(number)
        case .commandC: mapped = .copy
        case .commandO: mapped = .popOut
        case .commandDelete: mapped = .terminate(force: false)
        case .optionCommandDelete: mapped = .terminate(force: true)
        default: return nil
        }
        let monitor = model.systemMonitor
        let rows = monitor.rows(model.systemMonitorWindow.store.snapshot, filter: draft.wrappedValue.text)
        let effect = monitor.handle(mapped, rows: rows)
        guard effect != .unhandled else { return false }
        if model.performSystemMonitorEffect(effect) == .close { onDismiss() }
        return true
    }

    /// Keys on the Keep Awake and Lock Keyboard pages; nil leaves the key to keyword mode's usual handling.
    private func powerControlKey(_ key: AskCommandKey) -> Bool? {
        let mapped: PowerControlKey
        switch key {
        case .up: mapped = .up
        case .down: mapped = .down
        case .enter: mapped = .enter
        case let .number(number): mapped = .number(number)
        default: return nil
        }
        guard let outcome = model.handlePowerControlKey(mapped) else { return false }
        if outcome == .close { onDismiss() }
        return true
    }

    /// Keys for this Mac's configuration (`sys`); nil leaves the key to keyword mode's usual handling.
    private func systemInfoKey(_ key: AskCommandKey) -> Bool? {
        let mapped: SystemInfoKey
        switch key {
        case .up: mapped = .up
        case .down: mapped = .down
        case .enter: mapped = .enter
        case .tab: mapped = .tab
        case .shiftTab: mapped = .shiftTab
        case .escape: mapped = .escape
        case let .number(number): mapped = .number(number)
        case .commandC: mapped = .copy
        case .shiftCommandC: mapped = .copyReport
        default: return nil
        }
        let effect = model.systemInfo.handle(mapped, snapshot: model.systemInfoStore.snapshot,
                                             filter: draft.wrappedValue.text)
        guard effect != .unhandled else { return false }
        if model.performSystemInfoEffect(effect) == .close { onDismiss() }
        return true
    }

    var launcherCanOpenFeatureWindow: Bool {
        guard plugins.isActive, !active, !voice.isActive, model.workflowApproval == nil else { return false }
        // Notes and Reminders use their own open-original action.
        if plugins.plugin is AskAppleProductivitySearchPlugin { return false }
        if plugins.keyword?.pluginID == AskQuickAskPlugin.id {
            return !model.chatFeatureDisabled && model.quickAsk?.persisted == true
        }
        if pluginDisplay?.calendar == true || pluginDisplay?.systemMonitor == true { return true }
        // `sys` carries only its filter as output: there is no result to move into a window.
        if pluginDisplay?.systemInfo == true { return false }
        // The world clock has no window of its own; ⌘O stays out of its way.
        if pluginDisplay?.worldClock == true { return false }
        // Nor do Keep Awake and Lock Keyboard: their state lives in the menu bar and the HUD.
        if pluginDisplay?.powerControl != nil { return false }
        guard launcherPluginInputIsCurrent, plugins.canHandOff else { return false }
        // The result window renders text. Lists and images must keep their feature's interface.
        if let output = plugins.currentOutput {
            return output.items.isEmpty && output.image == nil && output.emoji == nil && !output.body.isEmpty
        }
        return plugins.plugin is AskPromptPlugin || plugins.plugin is AskTranslatePlugin
    }

    private func openLauncherFeatureWindow() {
        guard launcherCanOpenFeatureWindow, !launcherEditorIsComposing else { return }
        if plugins.keyword?.pluginID == AskQuickAskPlugin.id {
            Task { await model.openQuickAskInChat() }; return
        }
        if pluginDisplay?.calendar == true { _ = calendarKey(.commandO); return }
        if pluginDisplay?.systemMonitor == true { _ = systemMonitorKey(.commandO); return }
        performPluginAction(.init(kind: .openInWindow, title: L("ask.plugin.action.openInWindow"),
                                  symbol: "macwindow.on.rectangle", shortcut: .commandO))
    }

    /// ⌘O follows the independent window control; unsupported features never fall through to Chat.
    private func openChatOrMonitorWindow() {
        if plugins.plugin is AskAppleProductivitySearchPlugin {
            guard !active, !voice.isActive, model.workflowApproval == nil,
                  launcherPluginInputIsCurrent, !launcherEditorIsComposing,
                  let action = plugins.output?.action(for: .commandO) ?? plugins.failure?.action(for: .commandO) else { return }
            performPluginAction(action)
            return
        }
        if plugins.isActive { openLauncherFeatureWindow(); return }
        openChat()
    }

    /// A workflow waits for an answer in the bottom bar: ↩ allows, esc does not.
    private func approvalKey(_ key: AskCommandKey) -> Bool {
        guard launcher, !active, model.workflowApproval != nil, key == .enter || key == .escape else { return false }
        model.answerWorkflowApproval(key == .enter)
        return true
    }

    /// Arrows wrap through visible plugin items; the header owns the AI action.
    private func movePluginHighlight(_ delta: Int) {
        if moveAppSearchSelection(delta) { return }
        if plugins.output?.emoji != nil {
            _ = moveEmojiSelection(delta * EmojiResultsView.columns)
            return
        }
        if pluginHighlight == 0, plugins.moveSelection(delta) { return }
        pluginHighlight = 0
        if let indices = plugins.output?.selectableIndices, let index = delta < 0 ? indices.last : indices.first {
            plugins.selectItem(index)
        }
    }

    private func moveAppSearchSelection(_ delta: Int, horizontal: Bool = false) -> Bool {
        guard launcher, !active, plugins.keyword?.pluginID == AskAppSearchPlugin.id else { return false }
        guard plugins.isPlanCurrent else { return true }
        guard let output = plugins.output, output.applicationGrid, !output.items.isEmpty else { return false }
        pluginHighlight = 0
        plugins.selectItem(AskApplicationGrid.move(output.selectedItem, delta: delta,
                                                  count: output.items.count, horizontal: horizontal))
        return true
    }

    /// The search editor keeps focus while all four arrows choose emoji results.
    private func moveEmojiSelection(_ delta: Int) -> Bool {
        guard launcher, !active, plugins.plugin?.id == AskEmojiPlugin.id else { return false }
        guard plugins.isPlanCurrent else { return true }
        guard let output = plugins.output, output.emoji != nil, !output.items.isEmpty else { return false }
        if let next = EmojiResultsView.nextIndex(output.selectedItem, delta: delta, count: output.items.count) {
            plugins.selectItem(next)
        }
        return true
    }

    /// ⌫ in an empty editor in keyword mode turns the chip back into text.
    private func removeKeyword() -> Bool {
        guard launcher, !active, plugins.isActive else { return false }
        draft.wrappedValue.text = plugins.deactivate() ?? ""
        pluginReserve = 0
        return true
    }

    private var pluginHeight: CGFloat {
        if model.isNoteCaptureMode { return model.noteCapture.panelHeight }
        if plugins.keyword?.pluginID == AskQuickAskPlugin.id { return 300 }
        return pluginDisplay.map { AskLauncherHeightReserve.holding(pluginReserve, content: AskPluginResultsView.height(for: $0)) } ?? 0
    }

    /// The launcher offers its starting points until something is typed. They
    /// stay (disabled) while dictating, so the panel never jumps mid-recording.
    var showsLauncherSuggestions: Bool {
        launcher && !model.launcherHistoryMode && !launcherCollapsed && !plugins.isActive
            && !draft.wrappedValue.hasText && (draft.wrappedValue.references ?? []).isEmpty
            && (draft.wrappedValue.attachments ?? []).isEmpty && (draft.wrappedValue.skills ?? []).isEmpty
            && (draft.wrappedValue.mcpServers ?? []).isEmpty
            && !model.isLoadingAttachments(launcher: true) && !paletteOpen
    }

    /// What the launcher's home offers for its context; empty outside the launcher.
    ///
    /// Building it reads screen recording access (synchronous TCC IPC), and a
    /// dozen properties of one render read it: the header, hints, primary action,
    /// heights and rows. Clearing the input built it about eight times per render.
    /// Each render builds it once; handlers after the render see what it showed.
    private var home: [AskLauncherHome.Section] {
        guard showsLauncherSuggestions else { return [] }
        _ = homeAppsRevision
        if let sections = homeMemo.sections { return sections }
        let sections = model.presentedLauncherHome()
        homeMemo.sections = sections
        return sections
    }

    /// The home of the current render. A reference, so filling it never invalidates the view.
    private final class HomeMemo {
        var sections: [AskLauncherHome.Section]?
        var chips: (chips: [AskLauncherHome.Chip], teaching: Bool)?
        var destinations: (query: String, items: [AskLauncherNoMatch.Destination])?
        func reset() { sections = nil; chips = nil; destinations = nil }
    }

    @State private var homeMemo = HomeMemo()

    private var launcherHomeViewportHeight: CGFloat {
        let chromeHeight = AskMetrics.launcherHeight(editor: editorHeight, banners: 0)
            - AskMetrics.launcherGutter * 2 + supplementalHeight
        // Fit against a stable budget rather than the animated panel height,
        // otherwise a collapsed panel cannot grow to show its home rows.
        return max(0, AskMetrics.launcherWindowHeight - AskMetrics.launcherGutter * 2 - chromeHeight)
    }

    private var homeHeight: CGFloat {
        AskLauncherSuggestions.visibleHeight(for: home, maximum: launcherHomeViewportHeight)
    }

    private var launcherCollapsed: Bool {
        launcher && model.launcherIsCollapsed && !active && !paletteOpen && !contextPanelOpen
    }

    private var highlightedHomeItem: AskLauncherHome.Item? {
        let items = AskLauncherHome.items(home)
        return items.indices.contains(suggestionIndex) ? items[suggestionIndex] : items.first
    }

    // MARK: Empty results

    /// The home has nothing to list: the launcher greets instead (`AskLauncherWelcome`).
    private var showsLauncherWelcome: Bool { showsLauncherSuggestions && home.isEmpty }

    private var welcomeChips: (chips: [AskLauncherHome.Chip], teaching: Bool) {
        guard showsLauncherWelcome else { return ([], false) }
        if let chips = homeMemo.chips { return chips }
        let chips = model.presentedLauncherChips()
        homeMemo.chips = chips
        return chips
    }

    private var highlightedWelcomeChip: AskLauncherHome.Chip? {
        guard showsLauncherWelcome, let index = canvasHighlight else { return nil }
        let chips = welcomeChips.chips
        return chips.indices.contains(index) ? chips[index] : nil
    }

    /// The question carries context, which hides the home and quick results: the
    /// canvas offers questions about it instead (`AskLauncherContextHome`).
    private var launcherContextHome: AskLauncherContextHome.Content? {
        guard launcher, !active, !model.launcherHistoryMode, !launcherCollapsed, !plugins.isActive,
              !paletteOpen, pluginDisplay == nil else { return nil }
        return AskLauncherContextHome.content(draft.wrappedValue, loading: model.isLoadingAttachments(launcher: true))
    }

    private var highlightedContextStarter: AskLauncherContextHome.Starter? {
        guard let index = canvasHighlight, let starters = launcherContextHome?.starters,
              starters.indices.contains(index) else { return nil }
        return starters[index]
    }

    @State private var emptyCanvasSettled = false

    private struct EmptyCanvasUpdate: Equatable {
        var text: String
        var eligible: Bool
    }

    private var emptyCanvasUpdate: EmptyCanvasUpdate {
        .init(text: draft.wrappedValue.text, eligible: canShowLauncherNoMatch)
    }

    private var showsLauncherNoMatch: Bool { canShowLauncherNoMatch && emptyCanvasSettled }

    /// A settled canvas stays visible while typing; a new one waits out brief
    /// gaps between search batches instead of flashing on every keystroke.
    private var canShowLauncherNoMatch: Bool {
        return launcher && !active && !model.launcherHistoryMode && !launcherCollapsed && !paletteOpen
            && !plugins.isActive && pluginDisplay == nil && draft.wrappedValue.hasText
            && launcherContextHome == nil && !showsQuickResults
    }

    private var noMatchDestinations: [AskLauncherNoMatch.Destination] {
        guard showsLauncherNoMatch else { return [] }
        let query = draft.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let memo = homeMemo.destinations, memo.query == query { return memo.items }
        let items = model.launcherNoMatchDestinations(query: query)
        homeMemo.destinations = (query, items)
        return items
    }

    private var highlightedNoMatchDestination: AskLauncherNoMatch.Destination? {
        guard let index = canvasHighlight else { return nil }
        let destinations = noMatchDestinations
        return destinations.indices.contains(index) ? destinations[index] : nil
    }

    private var launcherOrbPalette: AskOrbPalette { .init(marked: model.markedStorage(launcher: true)) }

    private func sendContextStarter(_ starter: AskLauncherContextHome.Starter) {
        canvasHighlight = nil
        model.askFromLauncherContext(starter)
    }

    /// Puts a starter in the editor to change it before sending.
    private func fillContextStarter(_ starter: AskLauncherContextHome.Starter) {
        canvasHighlight = nil
        plainTextLead = AskLauncherContextHome.plainTextLead(of: starter.prompt)
        draft.wrappedValue.text = starter.prompt
    }

    /// The Ask AI row: the chat fallback Return takes when no destination is highlighted.
    private func askAIFromNoMatch() {
        canvasHighlight = nil
        let action = launcherChatFallback
        guard action.enabled, !launcherEditorIsComposing else { return }
        if action.mode == .openChat { openChat() } else { model.submitLauncher() }
    }

    /// Enters the destination's keyword with the typed text, as typing it would.
    private func pickNoMatchDestination(_ destination: AskLauncherNoMatch.Destination) {
        canvasHighlight = nil
        pluginHighlight = 0
        pluginReserve = 0
        if model.enterLauncherKeyword(destination.keyword, run: false) == .close { onDismiss() }
        reportHeight()
    }

    /// Runs a home row: a keyword on the selection, a question, or a conversation.
    /// A workflow chip runs at once when its input is optional or unused.
    private func pick(_ item: AskLauncherHome.Item) {
        let keyword: AskKeyword, run: Bool
        switch item {
        case let .row(row):
            switch row.action {
            case let .keyword(chosen): keyword = chosen; run = true
            case let .ask(question): model.askFromLauncherHome(question); return
            case let .conversation(id): model.openConversationFromLauncher(id); return
            case let .application(app): model.openQuickApp(app); onDismiss(); return
            }
        case let .chip(chip): keyword = chip.keyword; run = false
        }
        pluginHighlight = 0
        pluginReserve = 0
        if model.enterLauncherKeyword(keyword, run: run) == .close { onDismiss() }
        reportHeight()
    }
    private var sendControl: AskSendControl {
        guard !launcher else { return .send(enabled: canSend) }
        // The recovery card can be offscreen while the user reads the transcript.
        if model.canStopRecoveryFromComposer, !canSend { return .stop }
        let working = model.isBusy && model.runPhase?.offersStop != false
        return AskSendControl.resolve(busy: working, hasDraft: model.draft.canSend,
                                      canSend: canSend, editingQueued: editingQueued)
    }

    /// Problems to know about or fix, most urgent first. The workspace shows its
    /// send errors in the transcript, next to the answer they belong to.
    private var notices: [AskComposerNotice] {
        AskComposerNotice.resolve(
            sendError: launcher && model.submissionIssues[launcher] == nil ? model.error : nil,
            voiceError: voice.error,
            attachment: model.attachmentNotice(launcher: launcher),
            screenshot: launcher ? model.launcherScreenshotNotice : model.screenshotNotice
        )
    }
    @State private var noticesExpanded = false
    private var noticeRows: Int {
        AskComposerNotice.visibleCount(total: notices.count, expanded: noticesExpanded)
    }

    private func dismiss(_ kind: AskComposerNotice.Kind) -> (() -> Void)? {
        switch kind {
        case .screenshot:
            return { if launcher { model.launcherScreenshotNotice = nil } else { model.screenshotNotice = nil } }
        case .attachment:
            return { model.dismissAttachmentNotice(launcher: launcher) }
        case .sendError:
            return { model.error = nil }
        case .voice:
            return { voice.error = nil }
        }
    }

    var body: some View {
        // Each render builds the home at most once (see `home`).
        let _ = homeMemo.reset()
        card
            .environment(\.askContextImageAccess, imageAccess)
            .environment(\.askLauncherIconCache, launcher ? model.launcherIconCache : nil)
            .environment(\.askIconGeneration, model.plugins.resultGeneration)
            .environment(\.powerControlServices, .init(keepAwake: model.keepAwake, keyboardLock: model.keyboardLock))
            .task(id: AskContextImageModel.Identity(source: screenshotSource, epoch: imageAccess.epoch)) {
                await screenshotImage.load(screenshotSource, access: imageAccess)
            }
            .onDisappear { screenshotImage.cancel() }
            .background(GeometryReader { geometry in
                Color.clear.preference(key: AskComposerWidth.self, value: geometry.size.width)
                    .preference(key: AskComposerHeight.self, value: geometry.size.height)
            })
            .onPreferenceChange(AskComposerWidth.self) { width in
                if availableWidth == nil, !launcher, width > 0, abs(measuredWidth - width) > 0.5 {
                    measuredWidth = width
                }
            }
            .onPreferenceChange(AskComposerSupplementalHeight.self) { height in
                if abs(supplementalHeight - height) > 0.5 {
                    supplementalHeight = height
                    if launcher { reportHeight() }
                }
            }
            .onPreferenceChange(AskComposerHeight.self) { height in
                if !launcher, abs(cardHeight - height) > 0.5 { cardHeight = height }
            }
            .task(id: emptyCanvasUpdate) {
                guard canShowLauncherNoMatch else { emptyCanvasSettled = false; return }
                guard !emptyCanvasSettled else { return }
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                guard !Task.isCancelled, canShowLauncherNoMatch else { return }
                emptyCanvasSettled = true
            }
            .onChange(of: editorHeight) { _ in reportHeight() }
            .onChange(of: launcherCollapsed) { _ in reportHeight() }
            .onChange(of: showsLauncherSuggestions) { _ in canvasHighlight = nil; reportHeight() }
            .onChange(of: (draft.wrappedValue.attachments ?? []).count) { _ in canvasHighlight = nil }
            .onChange(of: showsQuickResults) { _ in updateFilePreview(); reportHeight() }
            // The home fills in as the context arrives after the panel shows.
            .onChange(of: model.launcherPresentationID) { _ in
                guard launcher else { return }
                suggestionIndex = 0; canvasHighlight = nil; pluginHighlight = 0; pluginReserve = 0; quickReserve = 0
                quickActions = nil; contextPanelOpen = false; closePalette()
                refreshQuickResults(); reportHeight()
            }
            .onChange(of: model.launcherHistoryMode) { _ in
                guard launcher else { return }
                quickReserve = 0; pluginReserve = 0; quickActions = nil
                refreshQuickResults(); updateFilePreview(); reportHeight()
            }
            .onChange(of: historyHeight) { _ in reportHeight() }
            .onChange(of: terminalPaneHeight) { _ in if launcher { reportHeight() } }
            .onChange(of: terminalHintHeight) { _ in if launcher { reportHeight() } }
            .onChange(of: homeHeight) { _ in reportHeight() }
            .onChange(of: model.noteCapture.panelHeight) { _ in
                if launcher, model.isNoteCaptureMode { reportHeight() }
            }
            .onChange(of: draft.wrappedValue.text) { _ in
                terminalHintIndex = 0
                if let pending = model.pendingTerminalRisk, pending.request.command != draft.wrappedValue.text {
                    model.cancelTerminalRisk()
                }
                canvasHighlight = nil
                if launcher, model.launcherHistoryMode { model.launcherHistoryIndex = 0 }
                refreshQuickResults()
                if !draft.wrappedValue.hasText {
                    reserveSettle?.cancel()
                    quickReserve = 0
                    pluginReserve = 0
                    reportHeight()
                } else if quickReserve > 0 || pluginReserve > 0 {
                    scheduleReserveSettle()
                }
                if draft.wrappedValue.hasText, !quickSearch.isSearching { reportHeight() }
            }
            .onChange(of: quickResults) { _ in quickResultsChanged(); quickSearch.recordRender() }
            .onChange(of: quickSearch.pendingResults) { _ in quickResultsChanged() }
            .onChange(of: quickSearch.isSearching) { searching in
                if !searching { scheduleReserveSettle() }
            }
            .onChange(of: pluginDisplay) { display in
                guard launcher else { return }
                if AskFileSearchPlugin.showsFileResults(for: plugins.keyword?.pluginID) {
                    searchInputTrace?.mark("file-view-updated")
                }
                updateFilePreview()
                if let followUp = display?.followUp {
                    // A workflow's actions run once per run; they close the launcher when they say so.
                    model.performWorkflowFollowUp(followUp, dismiss: onDismiss)
                    if followUp.closes { return }
                } else if display?.output?.dismisses == true {
                    // A workflow that only does something closes the launcher when it is done.
                    model.finishPluginResult(); onDismiss(); return
                }
                let reserve = display.map {
                    AskLauncherHeightReserve.holding(pluginReserve, content: AskPluginResultsView.height(for: $0))
                } ?? 0
                if reserve != pluginReserve { pluginReserve = reserve }
                reportHeight()
                scheduleReserveSettle()
            }
            .onChange(of: draft.wrappedValue.sentSelection) { _ in if launcher, plugins.isActive { refreshQuickResults() } }
            .onChange(of: noticeRows) { _ in reportHeight() }
            .onChange(of: submissionIssue) { _ in reportHeight() }
            .onChange(of: showsStrip) { _ in reportHeight() }
            .onChange(of: attachmentHeight) { _ in reportHeight() }
            .onPreferenceChange(AskCapturedStripHeight.self) { height in
                if height > 0, abs(attachmentHeight - height) > 0.5 { attachmentHeight = height }
            }
            .onChange(of: paletteOpen) { _ in reportHeight() }
            .onChange(of: paletteOpen ? model.commandContext(launcher: launcher) : nil) { context in
                guard let context else { return }
                commandContext = context
                refreshPalette()
            }
            .onChange(of: palette) { _ in if launcher { reportHeight() } }
            .onChange(of: active) { recording in
                if recording { closePalette(); contextPanelOpen = false }
                reportHeight()
            }
            .onAppear {
                searchVisible = true
                if launcher {
                    model.semanticSearch?.prepareForSearch()
                }
                refreshQuickResults(); reportHeight()
            }
            .onDisappear {
                reserveSettle?.cancel()
                if launcher {
                    searchVisible = false; quickSearch.cancel(); model.semanticSearch?.endSearch()
                }
            }
            .onChange(of: quickSearch.isVisible) { visible in
                guard launcher else { return }
                if visible {
                    model.semanticSearch?.prepareForSearch(); refreshQuickResults()
                } else {
                    model.semanticSearch?.endSearch()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AskAppIndex.didChange)) { notification in
                if (notification.object as AnyObject?) === model.appIndex {
                    homeAppsRevision += 1
                    refreshQuickResults(resetActions: false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AskFileIndex.didChange)
                .debounce(for: .milliseconds(80), scheduler: RunLoop.main)) { notification in
                if (notification.object as AnyObject?) === model.fileIndex { refreshSearchIndex() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .askLauncherSearchSettingsDidChange)) { notification in
                if let store = notification.object as? SettingsStore, store.defaults === model.modelLibrary.settings.defaults {
                    refreshSearchIndex(resetActions: true)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .hotkeySettingsDidChange)) { _ in
                voiceShortcut = model.modelLibrary.settings.activationHotkey
            }
    }

    private var card: some View {
        Group {
            if launcher, !active, let terminal = model.launcherTerminal {
                TerminalLauncherView(model: terminal, session: terminal.session,
                                     sessions: model.terminalLauncherSessions,
                                     select: model.resumeLauncherTerminal, new: model.newLauncherTerminal,
                                     close: model.closeLauncherTerminal, move: {
                                         model.moveLauncherTerminal(dismiss: onDismiss)
                                     }, back: { model.hideLauncherTerminal(showNotice: false) }, insert: {
                                         model.insertTerminalOutput($0, from: terminal, dismiss: onDismiss)
                                     }, commands: { terminalCenter.history.commands },
                                     error: model.passiveNotice)
                    .id(terminal.session.id)
                    .frame(height: max(160, min(terminalPaneHeight, availableHeight ?? terminalPaneHeight)))
                    .background {
                        if let glass { chrome.glassBackground(glass) } else { chrome.fill }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: chrome.corner, style: .continuous))
            } else {
                standardCard
            }
        }
    }

    private var standardCard: some View {
        VStack(spacing: 0) {
            if launcher && !launcherCollapsed {
                supplementalContent
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: AskComposerSupplementalHeight.self, value: geometry.size.height)
                    })
            } else if !launcher && hasSupplementalContent {
                ScrollView(.vertical) {
                    supplementalContent
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: AskComposerSupplementalHeight.self, value: geometry.size.height)
                        })
                }
                .frame(height: min(max(1, supplementalHeight), layout.supplementalMaximumHeight))
            }
            if launcher {
                launcherHeader
            } else {
                editorRow
                if !active, let feedback = model.capturedContentFeedback(launcher: false) {
                    AskCapturedContentFeedbackView(feedback: feedback) {
                        model.undoCapturedContent(launcher: false)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, chrome.horizontalInset)
                }
                footer
            }
            if launcher && !launcherCollapsed {
                ZStack(alignment: .top) {
                    // EmptyView does not participate in layout. Keep a real
                    // viewport while the last results disappear during shrinkage.
                    Color.clear
                    launcherResults
                }
                .frame(height: launcherResultsViewportHeight, alignment: .top)
                // The card's visible height follows the panel's motion frame by frame.
                .modifier(AskLauncherViewportClip(viewport: model.launcherViewport,
                                                  chrome: launcherChromeHeight,
                                                  available: availableHeight.map { $0 + AskMetrics.launcherGutter * 2 },
                                                  natural: launcherResultsViewportHeight))
            }
            if launcher && !launcherCollapsed {
                if showsFeatureBar {
                    launcherFeatureBar
                } else if showsChatBar {
                    launcherBar
                }
            }
        }
        .background {
            if let glass {
                chrome.glassBackground(glass)
                    .overlay {
                        if !launcher, colorScheme == .dark,
                           AskGlassBackground.effectiveMaterial(glass, reduceTransparency: reduceTransparency,
                               increasedContrast: contrast == .increased, style: interfaceStyle).drawsOwnEdge {
                            // Subdue the glass backplate without dimming the editor or controls.
                            AskWindowBackdrop.base(dark: true).opacity(0.5)
                        }
                    }
            } else {
                chrome.fill
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: chrome.corner, style: .continuous))
        .modifier(AskWorkspaceCardDepth(enabled: !launcher && (interfaceStyle.usesGlass || colorScheme == .light),
                                        corner: chrome.corner, material: glass))
        .modifier(AskVoiceBorder(voice: voice, context: contextID, radius: chrome.corner,
                                 idle: chrome.idleBorder(on: glass, increasedContrast: contrast == .increased),
                                 sheen: !launcher))
        .overlay {
            if editingQueued || dropTargeted {
                RoundedRectangle(cornerRadius: chrome.corner, style: .continuous)
                    .strokeBorder(AskTheme.accent, lineWidth: dropTargeted ? 2 : 1.5)
                    .allowsHitTesting(false)
            } else if temporaryTint {
                // Only a temporary conversation changes the edge: nothing here is saved.
                // Cloud and this Mac both keep the conversation, so their edge stays neutral.
                RoundedRectangle(cornerRadius: chrome.corner, style: .continuous)
                    .strokeBorder(AskTheme.temporaryTint.opacity(AskTheme.temporaryEdgeOpacity),
                                  style: StrokeStyle(lineWidth: 1.2, dash: AskTheme.temporaryDash))
                    .allowsHitTesting(false)
            }
        }
        .askAttachmentDrop(model: model, launcher: launcher, targeted: $cardDropTargeted)
        // The workspace palette floats above the card without moving the transcript.
        .overlay(alignment: .top) {
            if !launcher, paletteOpen {
                // Its height is known, so it sits exactly 8 pt above the card.
                let height = paletteHeight
                paletteView
                    .frame(height: height)
                    .offset(y: -height - 8)
                    .transition(.opacity)
            }
        }
        .transaction { transaction in
            if launcher {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    /// The results' own height: the voice panel, home, history, keyword or quick results.
    private var launcherNaturalResultsHeight: CGFloat {
        active ? voicePanelHeight : resultsHeight
    }

    /// Everything the launcher card shows besides its results area, gutters included.
    private var launcherChromeHeight: CGFloat {
        desiredLauncherHeight - launcherNaturalResultsHeight
    }

    /// An entered keyword owns the results area. Full-screen features include
    /// their own footer; other plugins keep only their actions and key hints.
    private var showsFeatureBar: Bool {
        !active && plugins.isActive && pluginDisplay != nil && terminalHintKeyword == nil
            && pluginDisplay?.permission == nil
            && pluginDisplay?.systemMonitor != true && pluginDisplay?.systemInfo != true
            && pluginDisplay?.calendar != true && pluginDisplay?.worldClock != true
            && pluginDisplay?.powerControl == nil
            && plugins.keyword?.pluginID != AskQuickAskPlugin.id && !model.isNoteCaptureMode
    }

    private var showsChatBar: Bool {
        active || terminalHintKeyword == nil && (!plugins.isActive || pluginDisplay == nil)
    }

    private var launcherBottomBarHeight: CGFloat {
        if showsFeatureBar { return 32 }
        return showsChatBar ? layout.footerHeight : 0
    }

    /// Results that fill whatever room they are given: they scroll or leave space below.
    /// Keyword views with a designed size (the system monitor, a long answer) do not.
    private var launcherResultsFillViewport: Bool {
        active || pluginDisplay == nil
    }

    /// The launcher keeps one height while it is expanded, like Spotlight: typing,
    /// deleting and new results never resize it, so nothing jumps or animates while
    /// the user types. Only the simple window mode's empty search bar is shorter, and
    /// a keyword view designed taller than the card makes it grow.
    private var terminalPaneHeight: CGFloat {
        guard launcher, !active, let terminal = model.launcherTerminal else { return 0 }
        if terminal.session.alternateScreen { return 520 }
        var height: CGFloat = 108
        for block in terminal.session.blocks {
            height += 48
            if block.endedAt == nil {
                height += terminal.session.liveOutputHeight
            } else {
                let rows = block.output.string.split(separator: "\n", maxSplits: 13)
                height += CGFloat(rows.count) * 16
            }
            if height >= 520 { return 520 }
        }
        return max(220, height)
    }

    private var launcherTargetHeight: CGFloat {
        if terminalPaneHeight > 0 { return terminalPaneHeight + AskMetrics.launcherGutter * 2 }
        if launcherCollapsed { return AskLauncherWindowMode.simpleHeight }
        if terminalHintKeyword != nil, !active {
            return launcherChromeHeight + terminalHintHeight
        }
        if model.isNoteCaptureMode { return launcherChromeHeight + model.noteCapture.panelHeight }
        let content = launcherResultsFillViewport ? 0 : launcherNaturalResultsHeight
        return max(AskLauncherWindowMode.expandedHeight, launcherChromeHeight + content)
    }

    /// The results area inside the launcher's fixed height; lists fill it and scroll.
    /// `AskLauncherViewportClip` shows as much of it as the card's visible height allows.
    private var launcherResultsViewportHeight: CGFloat {
        guard launcher, !launcherCollapsed else { return launcherNaturalResultsHeight }
        return max(0, launcherTargetHeight - launcherChromeHeight)
    }

    private var launcherResults: some View {
        Group {
            if active {
                // Recording takes the results' place at their height, so the panel stays put.
                AskVoicePanel(live: voice.live, listening: listening, height: launcherResultsViewportHeight)
            } else if let keyword = terminalHintKeyword {
                terminalHint(keyword)
            } else if model.launcherHistoryMode {
                AskLauncherInputHistoryView(model: model, store: inputHistory,
                                            viewportHeight: launcherResultsViewportHeight)
            } else if showsLauncherWelcome {
                let chips = welcomeChips
                AskLauncherWelcomeView(chips: chips.chips, teaching: chips.teaching, highlighted: $canvasHighlight,
                                       settings: model.modelLibrary.settings, palette: launcherOrbPalette,
                                       viewportHeight: launcherResultsViewportHeight,
                                       onPick: { pick(.chip($0)) },
                                       onEnableApps: model.quickAppsEnabled ? nil : {
                                           model.onOpenSettings?(.launcher)
                                           onDismiss()
                                       },
                                       onHistory: model.openLauncherInputHistory)
            } else if showsLauncherSuggestions {
                AskLauncherSuggestions(sections: home, highlighted: $suggestionIndex, onPick: pick,
                                       viewportHeight: launcherResultsViewportHeight,
                                       onHistory: model.openLauncherInputHistory)
                    .disabled(active)
            } else if let content = launcherContextHome {
                AskLauncherContextCanvas(content: content, attachments: draft.wrappedValue.attachments ?? [],
                                         highlighted: $canvasHighlight, palette: launcherOrbPalette,
                                         viewportHeight: launcherResultsViewportHeight,
                                         onSend: sendContextStarter, onFill: fillContextStarter,
                                         onRemove: (draft.wrappedValue.attachments ?? []).isEmpty ? nil : {
                                             canvasHighlight = nil
                                             model.removeLauncherAttachments()
                                         })
            } else if model.isNoteCaptureMode {
                AskNoteCaptureView(model: model, viewport: model.launcherViewport, chrome: launcherChromeHeight,
                                   available: availableHeight.map { $0 + AskMetrics.launcherGutter * 2 },
                                   natural: launcherResultsViewportHeight,
                                   onSubmit: runLauncherPrimaryAction,
                                   onOpen: { id in
                                       performPluginAction(.init(kind: .openNotes(id: id), title: "", symbol: ""))
                                   })
            } else if plugins.keyword?.pluginID == AskQuickAskPlugin.id {
                AskQuickAskView(model: model, viewport: model.launcherViewport, chrome: launcherChromeHeight,
                                available: availableHeight.map { $0 + AskMetrics.launcherGutter * 2 },
                                natural: launcherResultsViewportHeight, onSubmit: runLauncherPrimaryAction)
            } else if let pluginDisplay, pluginDisplay.systemMonitor {
                SystemMonitorLauncherView(store: model.systemMonitorWindow.store, model: model.systemMonitor,
                                          filter: draft.wrappedValue.text,
                                          windowOpen: model.systemMonitorWindow.isOpen,
                                          feedback: model.commandFeedback,
                                          onEffect: { effect in
                                              if model.performSystemMonitorEffect(effect) == .close { onDismiss() }
                                          })
            } else if let pluginDisplay, pluginDisplay.systemInfo {
                SystemInfoLauncherView(store: model.systemInfoStore, model: model.systemInfo,
                                       filter: draft.wrappedValue.text,
                                       feedback: model.commandFeedback,
                                       onEffect: { effect in
                                           if model.performSystemInfoEffect(effect) == .close { onDismiss() }
                                       })
            } else if let pluginDisplay, pluginDisplay.calendar {
                CalendarLauncherView(model: model.calendarLauncher, onEffect: performCalendarEffect,
                                     onSelect: { day in
                                         model.calendarLauncher.select(day)
                                         draft.wrappedValue.text = ""
                                     }, onHideEvents: model.hideCalendarEvents,
                                     feedback: model.commandFeedback,
                                     viewportHeight: launcherResultsViewportHeight)
                    .onAppear {
                        model.calendarLauncher.activate(text: draft.wrappedValue.text,
                                                        options: plugins.keyword?.options ?? [:],
                                                        language: AppLocalization.shared.language)
                    }
                    .onChange(of: draft.wrappedValue.text) { model.calendarLauncher.update($0) }
                    .onDisappear { model.calendarLauncher.close() }
            } else if let pluginDisplay, let command = pluginDisplay.powerControl {
                PowerControlLauncherView(command: command, query: draft.wrappedValue.text, model: model.powerControl,
                                         keepAwake: model.keepAwake, keyboardLock: model.keyboardLock,
                                         sleepSettings: model.systemSleepSettings, feedback: model.commandFeedback,
                                         viewportHeight: launcherResultsViewportHeight,
                                         onPerform: { action in
                                             if model.performPowerControl(action) == .close { onDismiss() }
                                         })
            } else if let pluginDisplay, pluginDisplay.worldClock {
                WorldClockLauncherView(model: model.worldClock, onEffect: performWorldClockEffect,
                                       feedback: model.commandFeedback,
                                       viewportHeight: launcherResultsViewportHeight)
                    .onAppear {
                        model.worldClock.activate(text: draft.wrappedValue.text,
                                                  options: plugins.keyword?.options ?? [:],
                                                  language: AppLocalization.shared.language)
                    }
                    .onChange(of: draft.wrappedValue.text) { model.worldClock.update($0) }
                    .onDisappear { model.worldClock.close() }
            } else if let pluginDisplay {
                AskPluginResultsView(display: pluginDisplay, question: draft.wrappedValue.text,
                                     minimumHeight: pluginHeight, viewportHeight: launcherResultsViewportHeight,
                                     onMain: runPluginMain, onAction: performPluginAction,
                                     translationSettings: model.translationSettingsModel,
                                     onAskAI: askAIFromPlugin,
                                     onHighlight: { pluginHighlight = $0 },
                                     onSelectItem: { id in
                                         guard plugins.isPlanCurrent, let output = plugins.currentOutput,
                                               let index = output.translation?.results.firstIndex(where: { $0.id == id })
                                                ?? output.items.firstIndex(where: { $0.id == id }) else { return false }
                                         return plugins.selectItem(index)
                                     }, calendarProvider: pluginDisplay.hint?.pluginID == AskCalendarPlugin.id
                                        ? model.calendarLauncher.provider : nil)
                    .overlay(alignment: .trailing) {
                        if let quickActions {
                            AskQuickActionPanelView(panel: quickActions, onAction: runPanelAction)
                        }
                    }
            } else if showsQuickResults, let quickResults = presentedQuickResults {
                AskQuickResultsView(results: quickResults, question: draft.wrappedValue.text,
                                    minimumHeight: resultsHeight, viewportHeight: launcherResultsViewportHeight,
                                    actions: quickActions,
                                    thumbnails: model.launcherSearchSettings.fileIcons == .thumbnails,
                                    onRun: { row, close in
                                        // A previous render may carry an old array index.
                                        // Resolve its identity against the current batch before running.
                                        guard let current = self.quickResults,
                                              let target = current.rows.first(where: {
                                                  current.identity(of: $0) == quickResults.identity(of: row)
                                              }) else { return }
                                        runQuickResult(target, close: close)
                                    },
                                    onHighlight: { index in
                                        guard !quickResultsArePending, quickResults.rows.indices.contains(index),
                                              let current = self.quickResults,
                                              let target = current.rows.firstIndex(where: {
                                                  current.identity(of: $0) == quickResults.identity(of: quickResults.rows[index])
                                              }) else { return }
                                        // Pointer motion within the highlighted row must not publish
                                        // the results again and re-render the launcher.
                                        guard current.highlighted != target || !current.chosen else { return }
                                        self.quickResults?.highlight(target)
                                    },
                                    onAction: runPanelAction, onShowFileActions: showQuickFileActions,
                                    calendarProvider: quickResults.features.contains {
                                        $0.keyword.pluginID == AskCalendarPlugin.id
                                    }
                                        ? model.calendarLauncher.provider : nil)
                    // Pending rows keep their brightness instead of flashing disabled
                    // on every keystroke. All keyboard and action paths also reject them.
                    .disabled(active)
                    .allowsHitTesting(!quickResultsArePending)
            } else if showsLauncherNoMatch {
                AskLauncherNoMatchView(query: draft.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                       searched: quickSearch.isCurrent(text: draft.wrappedValue.text)
                                           && quickSearch.showsEmptyState
                                           && (model.quickAppsEnabled || model.quickFilesEnabled),
                                       destinations: noMatchDestinations, highlighted: $canvasHighlight,
                                       palette: launcherOrbPalette, viewportHeight: launcherResultsViewportHeight,
                                       onAskAI: askAIFromNoMatch,
                                       onPick: pickNoMatchDestination)
            }
        }
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }

    private var submissionIssue: AskSubmissionIssue? { model.displayedSubmissionIssue(launcher: launcher) }

    private var showsScreenshotPermissionHint: Bool {
        !model.screenshotFeatureDisabled && !draft.wrappedValue.includeScreenshot && !model.screenCaptureAllowed
            && model.screenshotCapability(launcher: launcher).canAttach
    }

    private var hasSupplementalContent: Bool {
        showsScreenshotPermissionHint || submissionIssue != nil || !notices.isEmpty || (!launcher && !model.queuedMessages.isEmpty) || editingQueued
            || !(draft.wrappedValue.references ?? []).isEmpty || showsStrip
    }

    private var supplementalContent: some View {
        VStack(spacing: 0) {
            if launcher, !active, let pending = model.pendingTerminalRisk {
                TerminalRiskCard(risk: pending.risk, cancel: { model.cancelTerminalRisk() },
                                 confirm: { model.confirmTerminalRisk(completed: onDismiss) })
            }
            if showsScreenshotPermissionHint {
                Button { screenshotAction?() } label: {
                    Label(L("ask.capture.optIn"), systemImage: "camera.viewfinder")
                        .font(.system(size: 11))
                        .foregroundStyle(StudioTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(model.capturing)
                .padding(.horizontal, chrome.horizontalInset)
                .padding(.top, 8)
                .accessibilityIdentifier("ask.screenshot.optIn")
            }
            if let issue = submissionIssue {
                AskSubmissionIssueView(issue: issue, onModels: { model.onOpenSettings?(.models) },
                                       onSignIn: model.onSignIn)
                    .padding(.top, AskMetrics.bannerSpacing)
                    .padding(.horizontal, AskMetrics.composerNoticeInset)
            }
            if !notices.isEmpty {
                AskComposerNoticeStack(notices: notices, expanded: $noticesExpanded, dismiss: dismiss)
            }
            if !launcher, let id = model.selectedId {
                AskQueueBar(model: model, expanded: Binding(
                    get: { expandedQueues.contains(id) },
                    set: { if $0 { expandedQueues.insert(id) } else { expandedQueues.remove(id) } }
                ))
            }
            if editingQueued, let editing = model.sendQueue.editing {
                AskQueueEditingHeader(index: (model.queuedMessages.firstIndex { $0.id == editing.itemId } ?? 0) + 1,
                                      keepsDraft: editing.stash.canSend)
                    .padding(.horizontal, chrome.horizontalInset)
                    .padding(.top, 10)
            }
            if !(draft.wrappedValue.references ?? []).isEmpty {
                AskReferenceStrip(references: draft.references, locate: model.locateReference)
                    .padding(.horizontal, chrome.horizontalInset - 4)
                    .padding(.top, 10)
            }
            if showsStrip {
                AskAttachmentStripView(
                    items: attachedItems,
                    screenshot: screenshotThumbnail,
                    onPreview: { showingStripPreview = true },
                    onRemove: remove,
                    attachments: userAttachments,
                    loading: loadingAttachments,
                    onRemoveAttachment: { model.removeAttachment($0, launcher: launcher) },
                    choices: usesContentTiles ? [] : chosenTools,
                    onRemoveChoice: removeChoice,
                    draft: draft,
                    restored: launcher && model.launcherContextRestored,
                    capturing: model.capturing,
                    refreshSource: launcher ? { Task { await model.refreshLauncherContext() } } : nil,
                    sourceRefreshHelp: sourceRefreshHelp,
                    onScreenshotAction: screenshotAction,
                    screenshotCapturing: model.capturingScreenshot,
                    tiles: usesContentTiles
                )
                .disabled(active)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: AskCapturedStripHeight.self, value: geometry.size.height)
                })
                .padding(.horizontal, chrome.horizontalInset - 4)
                .padding(.top, 10)
                .popover(isPresented: $showingStripPreview) {
                    AskContextPreview(draft: draft, capturing: model.capturing, warning: model.captureWarning,
                                      recapture: { Task { await model.refreshScreenshot(launcher: launcher) } },
                                      remove: { remove(.screenshot); showingStripPreview = false })
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.8),
                           value: attachedItems.map(\.id) + userAttachments.map(\.id) + chosenTools.map(\.id))
            }
        }
    }

    private var paletteView: some View {
        AskCommandPaletteView(state: palette, compact: compactPalette,
                              maximumHeight: launcher ? nil : paletteMaximumHeight,
                              onPick: pickCommand, onHighlight: { palette.highlighted = $0 },
                              onManage: model.onOpenSettings.map { open in { closePalette(); open(.agent) } })
    }

    // MARK: - Slash commands

    private func slashChanged(_ query: AskSlashQuery?, typed: Bool) {
        guard let query, !active else { slash = nil; dismissedSlash = nil; closePalette(); return }
        if dismissedSlash == query.range.location { return }
        dismissedSlash = nil
        guard paletteOpen || typed else { return }
        slash = query
        refreshPalette()
    }

    /// Rebuilds the rows for the token: the commands, a submenu's choices, or
    /// the one command waiting for its argument. Nothing to show closes it.
    private func refreshPalette() {
        guard let slash else { closePalette(); return }
        let context = commandContext ?? model.commandContext(launcher: launcher)
        commandContext = context
        let commands = AskCommandCatalog.commands(context)
        var rows: [AskCommandMatcher.Match] = []
        var parent: AskCommand?
        if let argument = slash.argument {
            guard let command = commands.first(where: { $0.name == slash.name }) else { closePalette(); return }
            switch command.kind {
            case .submenu:
                parent = command
                rows = AskCommandMatcher.filter(AskCommandCatalog.submenu(command.action, context: context), query: argument)
            case .argument:
                var waiting = command
                waiting.detail = argument.isEmpty ? command.trailing : argument
                rows = [AskCommandMatcher.Match(command: waiting, score: 1, highlights: [])]
            default:
                closePalette(); return
            }
        } else {
            let listed = slash.name.isEmpty ? AskCommandCatalog.withRecent(commands, recent: context.recent) : commands
            rows = AskCommandMatcher.filter(listed, query: slash.name)
        }
        guard !rows.isEmpty else { closePalette(); return }
        palette.update(rows: rows, query: slash.argument ?? slash.name, parent: parent)
        withAnimation(.easeOut(duration: 0.15)) { paletteOpen = true }
    }

    private func closePalette() {
        commandContext = nil
        guard paletteOpen else { return }
        withAnimation(.easeOut(duration: 0.12)) { paletteOpen = false }
    }

    private func openChat() {
        guard !model.chatFeatureDisabled else { return }
        if plugins.keyword?.pluginID == AskQuickAskPlugin.id, model.quickAsk?.conversationId != nil {
            Task { await model.openQuickAskInChat() }; return
        }
        Task { await model.openChatFromLauncher() }
    }

    /// Esc steps back one layer (`AskLauncherEscape`); false closes the launcher.
    private func escapeKey() -> Bool {
        if model.isNoteCaptureMode { return model.noteCaptureKey(.escape) }
        return escapeFeatureKey()
    }

    private func escapeFeatureKey() -> Bool {
        if plugins.plugin is AskAppleProductivitySearchPlugin,
           AskAppleProductivitySearchPlugin.isPreview(plugins.request?.options ?? [:]) {
            performPluginAction(AskAppleProductivitySearchPlugin.backAction())
            return true
        }
        if pluginDisplay?.worldClock == true {
            if worldClockKey(.escape) {
                return true
            }
            let keyword = plugins.keyword?.keyword ?? AskWorldClockPlugin.keywords[0].keyword
            exitKeyword()
            draft.wrappedValue.text = keyword
            return true
        }
        if pluginDisplay?.calendar == true {
            if calendarKey(.escape) {
                return true
            }
            let keyword = plugins.keyword?.keyword ?? "cal"
            exitKeyword()
            draft.wrappedValue.text = keyword
            return true
        }

        // The monitor steps back first: the question, the chosen row, the focused card, the filter.
        if pluginDisplay?.systemMonitor == true {
            if systemMonitorKey(.escape) == true { return true }
            if !draft.wrappedValue.text.isEmpty {
                draft.wrappedValue.text = ""
                return true
            }
        }
        // `sys` steps back: the chosen row, the filter, then the section to the overview.
        if pluginDisplay?.systemInfo == true {
            if systemInfoKey(.escape) == true { return true }
            if !draft.wrappedValue.text.isEmpty {
                draft.wrappedValue.text = ""
                return true
            }
        }
        if plugins.plugin?.id == AskEmojiPlugin.id, !draft.wrappedValue.text.isEmpty {
            draft.wrappedValue.text = ""
            return true
        }
        // A typed duration goes first, then the page.
        if pluginDisplay?.powerControl != nil, !draft.wrappedValue.text.isEmpty {
            draft.wrappedValue.text = ""
            return true
        }
        if model.launcherClipboardPreview != nil {
            model.launcherClipboardPreview = nil
            return true
        }
        let step = AskLauncherEscape.resolve(.init(
            quickLook: AskQuickLook.shared.isVisible, menu: AskGlassMenuPresenter.shared.isShowing || contextPanelOpen,
            actions: quickActions != nil, approval: model.workflowApproval != nil,
            running: plugins.isRunning || (plugins.keyword?.pluginID == AskQuickAskPlugin.id && model.quickAskRunning), keyword: plugins.isActive
        ))
        switch step {
        case .closeQuickLook: AskQuickLook.shared.close()
        case .closeMenu:
            contextPanelOpen = false
            AskGlassMenuPresenter.shared.hide()
        case .closeActions: quickActions = nil
        case .declineApproval: model.answerWorkflowApproval(false)
        case .cancelRun:
            if plugins.keyword?.pluginID == AskQuickAskPlugin.id { model.stopQuickAsk() }
            else { _ = plugins.cancelRun() }
        case .exitKeyword: exitKeyword()
        case .closeLauncher: return false
        }
        return true
    }

    /// Leaves keyword mode, keeping the text typed after the keyword as plain launcher text.
    private func exitKeyword() {
        model.cancelTerminalRisk()
        let answeredQuickAsk = plugins.keyword?.pluginID == AskQuickAskPlugin.id && model.quickAsk?.conversationId != nil
        if plugins.keyword?.pluginID == AskQuickAskPlugin.id {
            model.stopQuickAsk()
            model.quickAsk?.restoreOnPresentation = false
        }
        if model.isTerminalCommandMode { draft.wrappedValue.text = "" }
        plugins.deactivate()
        // The question is already in its conversation. Do not reinterpret it as another keyword.
        if answeredQuickAsk { draft.wrappedValue.text = "" }
        pluginHighlight = 0
        pluginReserve = 0
        refreshQuickResults()
        reportHeight()
    }

    @State private var terminalHintIndex = 0

    private var terminalHintKeyword: AskKeyword? {
        guard launcher, plugins.keyword?.pluginID == AskTerminalCommandPlugin.id else { return nil }
        return plugins.keyword
    }

    private var terminalSuggestion: String? {
        guard terminalHintKeyword != nil else { return nil }
        return TerminalLauncherModel.History.suggestion(for: draft.wrappedValue.text,
                                                       commands: terminalCenter.history.commands)
    }

    private var terminalRecent: [String] {
        let text = draft.wrappedValue.text
        return Array(terminalCenter.history.commands.lazy.filter {
            $0 != text && (text.isEmpty || $0.localizedCaseInsensitiveContains(text))
        }.prefix(5))
    }

    private var terminalHintRoutes: [AskPluginAction.Shortcut] {
        draft.wrappedValue.text.isEmpty ? [.enter] : [.enter, .commandEnter, .optionEnter]
    }

    private var terminalHintCount: Int {
        terminalHintRoutes.count + terminalRecent.count + model.terminalHomeSessions.count
    }

    private var terminalHintHeight: CGFloat {
        guard terminalHintKeyword != nil else { return 0 }
        return min(354, CGFloat(terminalHintCount * 34 + 46))
    }

    private func activateTerminalHint(_ keyword: AskKeyword) {
        let index = max(0, min(terminalHintIndex, terminalHintCount - 1))
        if index < terminalHintRoutes.count {
            runTerminalHint(terminalHintRoutes[index], keyword: keyword)
        } else {
            let index = index - terminalHintRoutes.count
            if terminalRecent.indices.contains(index) {
                let command = terminalRecent[index]
                draft.wrappedValue.text = command
                runTerminalHint(.enter, keyword: keyword)
            } else {
                let sessions = model.terminalHomeSessions
                let index = index - terminalRecent.count
                if sessions.indices.contains(index) {
                    model.openTerminalHomeSession(sessions[index].id, dismiss: onDismiss)
                }
            }
        }
    }

    private func runTerminalHint(_ shortcut: AskPluginAction.Shortcut, keyword: AskKeyword) {
        let text = draft.wrappedValue.text
        guard model.launcherKeywords.contains(where: { $0.enabled && $0 == keyword }) else { return }
        if text.isEmpty, shortcut == .enter {
            if let recent = model.terminalLauncherSessions.max(by: { $0.lastActivity < $1.lastActivity }) {
                model.resumeLauncherTerminal(recent.id)
            } else {
                model.launchTerminal(settings: .init(options: keyword.options))
            }
            return
        }
        let destination: TerminalRunner = switch shortcut {
        case .commandEnter: TerminalRunSettings.alternateRunner(in: keyword.options)
        case .optionEnter: .external
        default: TerminalRunSettings.runner(in: keyword.options)
        }
        if let request = TerminalCommandRequest.configured(command: text, options: keyword.options,
                                                           destination: destination) {
            model.submitTerminalCommand(request, completed: onDismiss)
        } else {
            model.passiveNotice(TerminalCommandRequest.problem(with: text) ?? L("terminal.command.invalidTerminal"))
        }
    }

    private func terminalHintKey(_ key: AskCommandKey, keyword: AskKeyword) -> Bool {
        switch key {
        case .up: terminalHintIndex = max(0, terminalHintIndex - 1)
        case .down: terminalHintIndex = min(terminalHintCount - 1, terminalHintIndex + 1)
        case .right:
            guard let suggestion = terminalSuggestion else { return false }
            draft.wrappedValue.text = suggestion
        case .tab:
            let index = terminalHintIndex - terminalHintRoutes.count
            if terminalRecent.indices.contains(index) {
                draft.wrappedValue.text = terminalRecent[index]
            } else if let suggestion = terminalSuggestion {
                draft.wrappedValue.text = suggestion
            } else { return false }
        case .commandEnter: runTerminalHint(.commandEnter, keyword: keyword)
        case .optionEnter: runTerminalHint(.optionEnter, keyword: keyword)
        default: return false
        }
        return true
    }

    private func terminalHint(_ keyword: AskKeyword) -> some View {
        let settings = TerminalRunSettings(options: keyword.options)
        let showsDirectory = settings.startDirectory != .finder
            && TerminalRunSettings.runner(in: keyword.options) != .external
        let directory = showsDirectory
            ? TerminalRunSettings.abbreviate(terminalCenter.startingPath(for: settings), home: NSHomeDirectory())
            : nil
        return TerminalLauncherHint(
            keyword: keyword, text: draft.wrappedValue.text, directory: directory, recent: terminalRecent,
            sessions: model.terminalHomeSessions, highlighted: $terminalHintIndex
        ) {
            activateTerminalHint(keyword)
        }
    }

    private func commandKey(_ key: AskCommandKey) -> Bool {
        if launcher, model.pendingTerminalRisk != nil {
            switch key {
            case .commandEnter:
                model.confirmTerminalRisk(completed: onDismiss)
                return true
            case .escape: return model.cancelTerminalRisk()
            case .enter, .optionEnter: return true
            default: break
            }
        }
        if launcher, !active, let keyword = terminalHintKeyword, terminalHintKey(key, keyword: keyword) {
            return true
        }
        if launcher, key == .enter { runLauncherPrimaryAction(); return true }
        if launcher, key == .commandO { openChatOrMonitorWindow(); return true }
        if launcher, key == .commandEnter {
            if routeCommandKey(key) { return true }
            if plugins.isActive {
                if pluginDisplay?.offersAskAI == true { askAIFromPlugin() }
            } else {
                model.submitLauncher()
            }
            return true
        }
        return routeCommandKey(key)
    }

    private func routeCommandKey(_ key: AskCommandKey) -> Bool {
        // ⌥⌘N makes the launcher's question temporary; the workspace starts one from its title bar.
        if key == .optionCommandN {
            guard launcher, !active else { return false }
            model.toggleTemporary(launcher: true)
            return true
        }
        if launcher, !paletteOpen, model.launcherInputHistoryKey(key) { return true }
        if launcher, !active, !paletteOpen, !plugins.isActive, !draft.wrappedValue.hasText,
           key == .up, !showsLauncherSuggestions || suggestionIndex == 0 {
            model.openLauncherInputHistory()
            return true
        }
        if launcher, !active, key == .escape { return escapeKey() }
        if (key == .enter || key == .commandEnter),
           AskPermissionMode.command(draft.wrappedValue.text).recognized,
           AskPermissionMode.command(draft.wrappedValue.text).mode != nil || !paletteOpen {
            _ = model.consumeModeCommand(launcher: launcher)
            closePalette()
            return true
        }
        // Return can arrive before SwiftUI has refreshed the keyword hint.
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           ![AskSettingsPlugin.id, AskHelpPlugin.id].contains(plugins.hint?.pluginID ?? "") || pluginHighlight == 0 {
            let match = AskKeywordMatcher.match(draft.wrappedValue.text, keywords: plugins.availableKeywords)
            switch match {
            case let .hint(keyword) where keyword.pluginID == AskSettingsPlugin.id,
                 let .active(keyword, _) where keyword.pluginID == AskSettingsPlugin.id:
                performPluginAction(.init(kind: .openSettings, title: "", symbol: ""))
                return true
            case let .hint(keyword) where keyword.pluginID == AskHelpPlugin.id:
                performPluginAction(.init(kind: .openHelp(query: ""), title: "", symbol: ""))
                return true
            case let .active(keyword, argument) where keyword.pluginID == AskHelpPlugin.id:
                performPluginAction(.init(kind: .openHelp(query: argument.trimmingCharacters(in: .whitespacesAndNewlines)),
                                          title: "", symbol: ""))
                return true
            default: break
            }
        }
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           plugins.hint?.pluginID != AskClipboardPlugin.id || pluginHighlight == 0,
           model.enterLauncherKeywordFromText(pluginID: AskClipboardPlugin.id) {
            pluginHighlight = 0
            pluginReserve = 0
            return true
        }
        if launcher, key == .enter, !plugins.isActive {
            let match = AskKeywordMatcher.match(draft.wrappedValue.text, keywords: plugins.availableKeywords)
            let hasArgument: Bool
            switch match {
            case let .active(keyword, argument) where keyword.pluginID == AskNoteCapturePlugin.id:
                hasArgument = !argument.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            default: hasArgument = false
            }
            if model.enterLauncherKeywordFromText(pluginID: AskNoteCapturePlugin.id) {
                pluginHighlight = 0
                pluginReserve = 0
                // Entering a bare prefix only restores its draft; it never submits it.
                if hasArgument { model.submitNoteCapture() }
                return true
            }
        }
        if launcher, key == .enter, !plugins.isActive,
           model.enterLauncherKeywordFromText(pluginID: AskEmojiPlugin.id) {
            pluginHighlight = 0
            pluginReserve = 0
            return true
        }
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           plugins.hint?.pluginID != AskCalendarPlugin.id || pluginHighlight == 0,
           model.enterLauncherKeywordFromText(pluginID: AskCalendarPlugin.id) {
            pluginHighlight = 0
            pluginReserve = 0
            return true
        }
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           plugins.hint?.pluginID != AskWorldClockPlugin.id || pluginHighlight == 0,
           model.enterLauncherKeywordFromText(pluginID: AskWorldClockPlugin.id) {
            pluginHighlight = 0
            pluginReserve = 0
            return true
        }
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           plugins.hint?.pluginID != AskKillAppPlugin.id || pluginHighlight == 0,
           model.enterLauncherKeywordFromText(pluginID: AskKillAppPlugin.id) {
            pluginHighlight = 0
            pluginReserve = 0
            return true
        }
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           plugins.hint?.pluginID != AskSystemMonitorPlugin.id || pluginHighlight == 0,
           model.enterLauncherKeywordFromText(pluginID: AskSystemMonitorPlugin.id) {
            pluginHighlight = 0
            pluginReserve = 0
            return true
        }
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           plugins.hint?.pluginID != AskSystemInfoPlugin.id || pluginHighlight == 0,
           model.enterLauncherKeywordFromText(pluginID: AskSystemInfoPlugin.id) {
            pluginHighlight = 0
            pluginReserve = 0
            return true
        }
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           plugins.hint?.pluginID != AskHistoryPlugin.id || pluginHighlight == 0,
           model.enterLauncherKeywordFromText(pluginID: AskHistoryPlugin.id) {
            pluginHighlight = 0
            pluginReserve = 0
            return true
        }
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           plugins.hint?.pluginID != AskPrefixPlugin.id || pluginHighlight == 0,
           model.enterKeywordDirectoryFromLauncher() {
            pluginHighlight = 0
            pluginReserve = 0
            return true
        }
        if launcher, key == .enter, !plugins.isActive, !showsQuickResults,
           plugins.hint?.pluginID != AskOpenChatPlugin.id || pluginHighlight == 0 {
            let match = AskKeywordMatcher.match(draft.wrappedValue.text, keywords: model.launcherKeywords)
            switch match {
            case let .hint(keyword) where keyword.pluginID == AskOpenChatPlugin.id,
                 let .active(keyword, _) where keyword.pluginID == AskOpenChatPlugin.id:
                openChat()
                return true
            default: break
            }
        }
        guard paletteOpen else { return approvalKey(key) || pluginKey(key) || quickResultsKey(key) }
        switch key {
        case .up: palette.move(-1)
        case .down: palette.move(1)
        case .enter: pickCommand(palette.highlighted)
        case .tab: complete()
        case .escape:
            dismissedSlash = slash?.range.location
            closePalette()
        case .commandEnter, .optionEnter, .shiftTab, .commandR, .commandD, .commandC, .shiftCommandC, .commandE,
             .commandZ, .commandS, .commandB, .commandO, .right, .commandY, .optionCommandC, .shiftCommandEnter, .commandDown,
             .number, .commandDelete, .optionCommandDelete, .left, .commandLeft, .commandRight, .commandT, .commandN, .optionCommandN,
             .optionUp, .optionDown, .optionLeft, .optionRight:
            // ⌘Return sends as before, with the palette still open; the rest are the editor's.
            return false
        }
        return true
    }

    /// Replaces the slash token in the draft and keeps the palette following it.
    private func replaceSlash(with replacement: String) {
        guard let current = slash else { return }
        let text = current.replacing(in: draft.wrappedValue.text, with: replacement)
        draft.wrappedValue.text = text
        let caret = current.range.location + (replacement as NSString).length
        slash = AskSlashQuery.parse(text, caret: caret)
    }

    /// Tab writes the highlighted name out, opening its choices or argument.
    private func complete() {
        guard let command = palette.highlightedCommand, command.enabled else { return }
        if palette.parent != nil || command.plain { pickCommand(palette.highlighted); return }
        switch command.kind {
        case .submenu, .argument: replaceSlash(with: "/" + command.name + " ")
        default: replaceSlash(with: "/" + command.name)
        }
        refreshPalette()
    }

    private func pickCommand(_ index: Int) {
        guard palette.rows.indices.contains(index) else { return }
        let command = palette.rows[index].command
        guard command.enabled else { return }
        if palette.parent == nil, command.kind == .submenu || (command.kind == .argument && slash?.argument == nil) {
            replaceSlash(with: "/" + command.name + " ")
            refreshPalette()
            return
        }
        if command.action == .help {
            replaceSlash(with: "/")
            refreshPalette()
            return
        }
        let argument = command.kind == .argument ? slash?.argument : nil
        // An argument command waits until something follows its name.
        if command.kind == .argument, (argument ?? "").trimmingCharacters(in: .whitespaces).isEmpty { return }
        replaceSlash(with: "")
        slash = nil
        closePalette()
        model.runCommand(command, argument: argument, launcher: launcher)
    }

    /// ⌘/ starts a command where the caret is; typing "/" does the same.
    private func startCommand() {
        if paletteOpen { closePalette(); return }
        let text = draft.wrappedValue.text
        let prefix = text.isEmpty || text.last?.isWhitespace == true ? "/" : " /"
        draft.wrappedValue.text = text + prefix
        dismissedSlash = nil
        slashChanged(AskSlashQuery.parse(draft.wrappedValue.text, caret: (draft.wrappedValue.text as NSString).length), typed: true)
    }

    /// Quotes waiting in the draft name what the follow-up is about. The
    /// launcher says what it does besides asking: search and calculate.
    private var placeholder: String {
        if launcher, model.launcherHistoryMode { return L("ask.inputHistory.filter") }
        if launcher, let plugin = plugins.plugin {
            if let placeholder = pluginDisplay?.permission?.inputPlaceholder { return placeholder }
            let lines = draft.wrappedValue.sentSelection.map { AskPresentation.lineCount($0) }
            return plugin.placeholder(selectionLines: lines)
        }
        if launcher {
            return L(model.isTemporaryComposer(launcher: true) ? "ask.launcher.placeholder.temporary" : "ask.launcher.placeholder")
        }
        return AskReferenceStrip.placeholder(count: draft.wrappedValue.references?.count ?? 0)
            ?? L(model.selectedId != nil ? "ask.followup.placeholder"
                : model.conversationKind(launcher: false) == .work ? "ask.input.placeholder.work" : "ask.input.placeholder")
    }

    private func historyKey(_ key: AskCommandKey) -> Bool {
        // Return shares the primary action's readiness and duplicate-activation guard.
        launcher && key != .enter && model.launcherInputHistoryKey(key)
    }

    private func removeChoice(_ choice: AskChosenTool) {
        switch choice.kind {
        case .skill: model.removeChoice(skill: choice.name, launcher: launcher)
        case .mcpServer: model.removeChoice(mcpServer: choice.name, launcher: launcher)
        }
    }

    /// Backspace in an empty editor removes the last token, as in a token field.
    private func removeLastChoice() -> Bool {
        guard let last = chosenTools.last else { return false }
        removeChoice(last)
        return true
    }

    private func emptyLauncherBackspace() -> Bool {
        if model.launcherHistoryMode { model.leaveLauncherInputHistory(); return true }
        return removeKeyword()
    }

    private var editorField: some View {
        AskComposerTextView(
            text: draft.text,
            placeholder: placeholder,
            placeholderSingleLine: launcher,
            placeholderColor: launcher ? AskTheme.launcherPlaceholderText : StudioTheme.textSecondary,
            defersCompositionUpdates: launcher || model.launcherHistoryMode || plugins.plugin?.id == AskEmojiPlugin.id,
            usesKeyViewTabs: plugins.plugin?.id == AskEmojiPlugin.id,
            voice: voice,
            contextID: contextID,
            caretRequestID: launcher ? model.launcherHistoryFillID : nil,
            fontSize: chrome.editorFontSize,
            monospaced: launcher && terminalHintKeyword != nil,
            ghost: terminalSuggestion.map { String($0.dropFirst(draft.wrappedValue.text.count)) } ?? "",
            maximumHeight: layout.editorMaximumHeight,
            onSubmit: submit,
            onDismiss: { if editingQueued { model.cancelQueuedEdit() } else { onDismiss() } },
            onHeightChange: { editorHeight = $0 },
            onAttach: { model.addAttachments($0, launcher: launcher) },
            onDropTargetChange: { editorDropTargeted = $0 },
            onSlashQuery: launcher ? nil : slashChanged,
            onCommandKey: commandKey,
            onHistoryKey: historyKey,
            onHorizontalArrow: launcher ? moveLauncherHorizontal : nil,
            onEmptyBackspace: launcher ? emptyLauncherBackspace
                : usesContentTiles && !chosenTools.isEmpty ? removeLastChoice : nil,
            onOpenChat: launcher ? openChatOrMonitorWindow : nil,
            onKindShortcut: { model.toggleConversationKind(launcher: launcher) },
            onContextShortcut: launcher ? toggleContextPanel : nil,
            onAcceptedInput: launcher ? { searchInputTrace = $0 } : nil
        )
        .frame(height: min(editorHeight, layout.editorMaximumHeight))
        .disabled(model.isOpeningChat || (!launcher && model.isLoadingSelection)
                  || (launcher && model.isNoteCaptureMode && model.noteCapture.saving))
    }

    private var editorRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            if usesContentTiles, !chosenTools.isEmpty {
                AskChosenToolTokens(tools: chosenTools, onRemove: removeChoice)
                    .disabled(active)
            }
            editorField
        }
        .padding(.horizontal, chrome.horizontalInset)
        .padding(.top, layout.editorTopInset)
        .padding(.bottom, layout.editorBottomInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Launcher

    /// The launcher's first row: the recording dot while dictating,
    /// the editor (the words being recognised), then the microphone
    /// and primary/window actions, or the elapsed time, cancel and stop while recording.
    private var launcherHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            if active {
                AskVoiceOrb(live: voice.live, listening: listening)
                    .padding(.vertical, 2)
            }
            if !active, let keyword = plugins.keyword, let plugin = plugins.plugin {
                Group {
                    if plugin.id == AskCalendarPlugin.id {
                        CalendarKeywordChip(model: model.calendarLauncher)
                    } else if plugin.id == AskWorldClockPlugin.id {
                        WorldClockKeywordChip(model: model.worldClock)
                    } else {
                        AskKeywordChip(title: pluginDisplay?.permission?.inputTitle ?? plugin.inputChipTitle(for: keyword), symbol: plugin.symbol,
                                       detail: plugin.chipDetail(for: keyword,
                                                                 language: AppLocalization.shared.language),
                                       tint: plugin.keywordColor, keyword: keyword)
                    }
                }.padding(.vertical, 2)
            }
            if !active, model.launcherHistoryMode {
                Text(L("ask.inputHistory.chip")).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AskTheme.accent).padding(.horizontal, 7).padding(.vertical, 6)
                    .background(AskTheme.launcherSelection, in: RoundedRectangle(cornerRadius: 6))
                    .padding(.top, 3)
            }
            editorField
                // The text sits 2pt high in its view; this centres it on the 34pt buttons.
                .offset(y: 2)
                .opacity(active ? 0 : 1)
                .overlay(alignment: .topLeading) {
                    if active {
                        AskVoiceLiveText(live: voice.live, listening: listening, existing: draft.wrappedValue.text,
                                         fontSize: chrome.editorFontSize)
                            .frame(height: AskMetrics.composerControlHeight)
                    }
                }
            if active {
                AskVoiceElapsed(live: voice.live)
                    .frame(height: AskMetrics.composerControlHeight)
                Button { voice.cancel() } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .frame(width: AskMetrics.composerControlHeight, height: AskMetrics.composerControlHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(StudioTheme.textSecondary)
                .help(L("ask.voice.cancel"))
                .accessibilityLabel(L("ask.voice.cancel"))
                .accessibilityIdentifier("ask.voice.cancel")
            }
            if !active, !plugins.isActive, !model.launcherHistoryMode, !paletteOpen {
                TerminalSessionStatusButton(sessions: model.terminalHomeSessions, open: {
                    model.openTerminalHomeSession($0, dismiss: onDismiss)
                }, end: model.endTerminalHomeSession)
            }
            AskVoiceButton(voice: voice, contextID: contextID, enabled: true, shortcut: voiceShortcut)
                .frame(width: AskMetrics.composerControlHeight, height: AskMetrics.composerControlHeight)
                .accessibilityLabel(AskVoiceButton.title(phase: voice.phase,
                                                        contextMatches: voice.context == contextID))
                .accessibilityIdentifier("ask.composer.voice")
            if !active {
                if launcherCanOpenFeatureWindow {
                    Button(action: openLauncherFeatureWindow) {
                        Image(systemName: "macwindow.on.rectangle")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: AskSendButton.size, height: AskSendButton.size)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(StudioTheme.textSecondary)
                    .help(L("ask.plugin.action.openInWindow") + " · ⌘O")
                    .accessibilityLabel(L("ask.plugin.action.openInWindow"))
                    .accessibilityIdentifier("ask.launcher.featureWindow")
                    .modifier(AskLauncherShortcutBadge(key: "O", leadingInset: 24, topInset: -5))
                }
                let primary = launcherButtonAction
                if primary.mode != .openChat || !model.chatFeatureDisabled {
                    AskLauncherOpenChatButton(mode: primary.mode, enabled: primary.enabled, waiting: primary.waiting,
                                              disabledReason: primary.disabledReason,
                                              hintOverride: launcherButtonOpensChat ? primary.title + " · ⌘O" : nil,
                                              tint: AskTheme.sendFill, ink: AskTheme.sendInk, glows: false,
                                              action: runLauncherButtonAction)
                }
            }
        }
        .padding(.horizontal, chrome.horizontalInset)
        .padding(.top, layout.editorTopInset)
        .padding(.bottom, layout.editorBottomInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Under the results: the model and switches, then what the keys do now.
    private var launcherBar: some View {
        HStack(spacing: 4) {
            AskConversationKindSwitch(selection: model.conversationKind(launcher: true), compact: true,
                                      onToggle: { model.toggleConversationKind(launcher: true) },
                                      onSelect: { model.setConversationKind($0, launcher: true) })
            .disabled(active)
            composerTools
                // Command-K keeps the context panel reachable without adding a footer control.
                // It is a glass menu like the composer's others: the same material, and Esc closes only it.
                .askMenu(isPresented: $contextPanelOpen, glass: true) {
                    AskObservedContent(model: model) {
                        AskObservedContent(model: screenshotImage) { contextPanel }
                    }
                }
            modelMenu
            permissionModeMenu
            selectionChip
                .disabled(active)
                .opacity(Self.recordingDim(active))
            // In the launcher the empty space moves the panel; it lays out exactly like the spacer.
            Spacer(minLength: 8)
                .frame(maxHeight: .infinity)
                .background { if let windowDrag { AskWindowDragArea(handlers: windowDrag) } }
            Group {
                if let approval = model.workflowApproval, !active {
                    AskWorkflowApprovalView(approval: approval) { model.answerWorkflowApproval($0) }
                        .layoutPriority(1)
                } else if let actions = model.currentWorkflowActions, !active {
                    AskWorkflowActionsSummaryView(state: actions)
                        .layoutPriority(1)
                } else if let feedback = model.capturedContentFeedback(launcher: true), !active {
                    AskCapturedContentFeedbackView(feedback: feedback) {
                        model.undoCapturedContent(launcher: true)
                    }
                    .layoutPriority(1)
                } else if let feedback = model.commandFeedback, !active {
                    AskComposerFootnote(text: feedback)
                        .transition(.opacity)
                        .layoutPriority(1)
                } else if model.previewServiceNeedsAttention, !active {
                    previewServiceButton
                } else {
                    // The longest version that fits after the model; nothing when even the main key does not.
                    ViewThatFits(in: .horizontal) {
                        ForEach(AskLauncherContext.hintTiers(launcherHint), id: \.self) { hint in
                            Text(hint)
                                .font(.system(size: 11))
                                .foregroundStyle(AskTheme.launcherMetaText)
                                .lineLimit(1)
                        }
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .accessibilityHidden(true)
                    // Passive hints share the empty bar's drag behavior.
                    .overlay { if let windowDrag { AskWindowDragArea(handlers: windowDrag) } }
                    // Shorten the passive hints before shrinking the model control.
                    .layoutPriority(0.5)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: model.commandFeedback)
        .padding(.leading, chrome.footerLeadingInset)
        .padding(.trailing, 14)
        .frame(height: layout.footerHeight)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            if !showsGlassLauncherBar {
                Rectangle().fill(AskTheme.launcherSeparator).frame(height: 1).padding(.horizontal, 12)
            }
        }
    }

    /// In keyword mode, leave room for plugin feedback without showing the
    /// chat model, permission or context switches.
    private var launcherFeatureBar: some View {
        HStack(spacing: 8) {
            if let approval = model.workflowApproval {
                AskWorkflowApprovalView(approval: approval) { model.answerWorkflowApproval($0) }
            } else if let actions = model.currentWorkflowActions {
                AskWorkflowActionsSummaryView(state: actions)
            } else if let feedback = model.capturedContentFeedback(launcher: true) {
                AskCapturedContentFeedbackView(feedback: feedback) {
                    model.undoCapturedContent(launcher: true)
                }
            } else if let feedback = model.commandFeedback {
                AskComposerFootnote(text: feedback)
            } else {
                Text(launcherSecondaryHint)
                    .font(.system(size: 11))
                    .foregroundStyle(AskTheme.launcherMetaText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.previewServiceNeedsAttention, model.plugins.plugin?.id == AskClipboardPlugin.id {
                previewServiceButton
            }
        }
        .padding(.horizontal, 16)
        .frame(height: launcherBottomBarHeight)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.launcher.featureBar")
        .overlay(alignment: .top) {
            Rectangle().fill(AskTheme.launcherSeparator).frame(height: 1).padding(.horizontal, 12)
        }
    }

    private var previewServiceButton: some View {
        Button { model.openPreviewServiceSettings() } label: {
            Label(L("settings.services.title"), systemImage: "exclamationmark.circle")
                .font(.system(size: 11))
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ask.launcher.previewService")
    }

    private var launcherHint: String {
        if !active {
            return AskLauncherContext.supportingHint(
                secondary: launcherSecondaryHint, primary: launcherPrimaryAction,
                canAskAI: pluginDisplay?.translation != true
                    && (pluginDisplay.map { $0.offersAskAI } ?? model.launcherDraft.canSend),
                canOpenFeatureWindow: pluginDisplay?.translation != true && launcherCanOpenFeatureWindow
            )
        }
        return launcherSecondaryHint
    }

    private var launcherSecondaryHint: String {
        if !active, model.isNoteCaptureMode { return L("ask.noteCapture.hint") }
        if !active, model.launcherHistoryMode { return L("ask.inputHistory.hint") }
        if !active, plugins.keyword?.pluginID == AskQuickAskPlugin.id { return L("ask.quickAsk.hint") }
        if !active, let pluginDisplay { return AskPluginResultsView.hint(for: pluginDisplay) }
        if !active, highlightedWelcomeChip != nil { return L("ask.home.hint.chip") }
        if !active, highlightedContextStarter != nil { return L("ask.launcher.context.hint") }
        if !active, highlightedNoMatchDestination != nil { return L("ask.launcher.noMatch.hint") }
        if !active, showsLauncherSuggestions, let item = highlightedHomeItem {
            let hint = AskLauncherSuggestions.hint(for: item, hasContext: contextToken != nil)
            return inputHistory.enabled ? L("ask.inputHistory.homeHint") + " · " + hint : hint
        }
        return AskLauncherContext.hint(voice: active ? voice.phase : .idle,
                                quickResults: showsQuickResults && !showsLauncherSuggestions ? presentedQuickResults : nil,
                                hasContext: contextToken != nil)
    }

    /// The launcher's results area: its starting points or quick results.
    private var historyHeight: CGFloat {
        launcher && model.launcherHistoryMode
            ? AskLauncherInputHistoryView.height(count: model.launcherHistoryEntries.count) : 0
    }

    private var resultsHeight: CGFloat {
        if model.launcherHistoryMode { return historyHeight }
        if showsLauncherSuggestions { return homeHeight }
        if pluginDisplay != nil { return pluginHeight }
        // Attachments, tools and quotes hide quick results, including their reserved height.
        if showsStrip || !(draft.wrappedValue.references ?? []).isEmpty { return 0 }
        if showsQuickResults, let quickResults = presentedQuickResults {
            return AskLauncherHeightReserve.holding(quickReserve, content: AskQuickResultsView.height(for: quickResults))
        }
        // Keep the viewport until typing settles, including a final empty batch.
        return quickReserve
    }

    private var voicePanelHeight: CGFloat { max(AskVoicePanel.minimumHeight, resultsHeight) }

    private var contextPanel: some View {
        AskLauncherContextPanel(
            draft: draft, thumbnail: screenshotThumbnail, screenshotState: screenshotState,
            restored: model.launcherContextRestored, capturing: model.capturing,
            screenshotCapturing: model.capturingScreenshot,
            setIncluded: { kind, included in
                if included {
                    model.restoreCapturedContent(kind, launcher: true)
                } else {
                    model.removeCapturedContent(kind, launcher: true)
                }
            },
            toggleScreenshot: screenshotToggleAction,
            fixScreenshot: screenshotFixAction,
            recapture: { Task { await model.refreshScreenshot(launcher: true) } },
            refresh: model.launcherContextRestored ? { Task { await model.refreshLauncherContext() } } : nil,
            refreshTitle: model.launcherReplacementAppName.map { L("ask.context.panel.useApp", $0) }
                ?? L("ask.context.refresh")
        )
    }

    /// Grants access to, or retries, a screenshot that failed.
    private var screenshotFixAction: (() -> Void)? {
        if case .failed = screenshotState { return screenshotAction }
        return nil
    }

    /// ⌘K opens and closes the context panel.
    private func toggleContextPanel() -> Bool {
        guard launcher, !active, contextToken != nil else { return false }
        contextPanelOpen.toggle()
        return true
    }

    private var temporaryTint: Bool { model.isTemporaryComposer(launcher: launcher) }

    private var footer: some View {
        HStack(spacing: 4) {
            composerTools
            permissionModeMenu
            // Screenshot and memory switch in the "+" menu; only selected text keeps a chip.
            selectionChip
                .disabled(active)
                .opacity(Self.recordingDim(active))
            Spacer(minLength: layout.condensedFooter ? 0 : 8)
            // Keep the recording label's space when it fits. An idle reservation
            // must not push the context entry or send button outside a narrow card.
            if !layout.condensedFooter {
                ViewThatFits(in: .horizontal) {
                    voiceStatus
                    if !active { Color.clear.frame(width: 0, height: 0) }
                }
                .layoutPriority(active ? 1 : -1)
            }
            if !launcher, !layout.condensedFooter, onToggleUsage != nil,
               let context = model.usageContext, context.remaining != nil {
                AskContextUsageButton(context: context) { onToggleUsage?() }
            }
            modelMenu
            AskVoiceButton(voice: voice, contextID: contextID,
                           enabled: launcher || !model.isLoadingSelection,
                           shortcut: voiceShortcut)
                .frame(width: AskMetrics.composerControlHeight, height: AskMetrics.composerControlHeight)
                .accessibilityLabel(AskVoiceButton.title(phase: voice.phase, contextMatches: voice.context == contextID))
                .accessibilityIdentifier("ask.composer.voice")
            if editingQueued {
                AskQueueEditActions(canSave: model.draft.canSend, compact: layout.condensedFooter,
                                    onCancel: { model.cancelQueuedEdit() },
                                    onSave: { model.saveQueuedEdit() })
            } else {
                if canSend, model.canStopRecoveryFromComposer {
                    AskStopButton { model.stopFromComposer() }
                }
                Group {
                    switch sendControl {
                    case .stop:
                        if model.isGeneratingImage {
                            AskStopButton(waitsForImage: true) { model.stop() }
                        } else { AskStopButton { model.stopFromComposer() } }
                    case let .send(enabled):
                        AskSendButton(enabled: enabled, tint: AskTheme.sendFill, ink: AskTheme.sendInk,
                                      glows: false, action: submit)
                    }
                }
                .accessibilityIdentifier("ask.composer.send")
            }
        }
        .padding(.leading, chrome.footerLeadingInset)
        .padding(.trailing, 10)
        .frame(height: layout.footerHeight)
        .frame(maxWidth: .infinity)
        .background {
            AskSlashShortcut(disabled: active || (!launcher && model.isLoadingSelection), action: startCommand)
        }
    }

    /// Only work uses tools, so a chat has no permission mode to show. A task shows one
    /// control for where it works and with what permission: its folders and tool mode.
    @ViewBuilder private var permissionModeMenu: some View {
        if model.conversationKind(launcher: launcher) == .work {
            // A started task's folders are its own; only folders added for the next message are named.
            // A new task names its folders in the bar under the composer (GUL-464), so the
            // composer keeps only the permission; a started task names folders it adds.
            AskWorkEnvironmentButton(model: model, launcher: launcher,
                                     compact: launcher || layout.condensedFooter
                                         || model.canChangeConversationKind(launcher: false)
                                         || !AskWorkEnvironmentButton.hasPendingFolders(draft.wrappedValue))
                .disabled(active || (!launcher && model.isLoadingSelection))
                .opacity(Self.recordingDim(active))
        }
    }

    /// "+" stays at the leading edge of both composers. Where a new conversation is
    /// kept is chosen in its menu; once started, the header marks it.
    private var composerTools: some View {
        AskAttachButton(model: model, launcher: launcher,
                        disabled: active || (!launcher && model.isLoadingSelection),
                        context: { addMenuContext }, screenshot: screenshotImage)
            .opacity(Self.recordingDim(active))
    }

    /// The new workspace page chooses storage in its bar (GUL-464); memory stays in "+".
    private var barOwnsConversationSettings: Bool { !launcher && model.selectedId == nil }

    /// The "+" menu's switches and storage choice, read when the menu draws.
    private var addMenuContext: AskAddMenuContext {
        let value = draft.wrappedValue
        let storage = AskLocalModeStatus.make(model: model, signedIn: model.isSignedIn, launcher: launcher)
        return AskAddMenuContext(
            switches: AskAddMenuSwitch.make(
                items: contextItems.filter { !model.screenshotFeatureDisabled || $0.kind != .screenshot },
                selectionText: value.selection.flatMap { $0.isEmpty ? nil : $0 },
                screenshot: model.capturingScreenshot ? nil : screenshotThumbnail,
                actions: { kind in
                    switch kind {
                    case .screenshot: screenshotToggleAction
                    case .memory: active ? nil : memoryToggle
                    case .selection: model.capturing || active ? nil : selectionToggle
                    case .source: nil
                    }
                }),
            storage: storage.changeable && !barOwnsConversationSettings ? storage : nil,
            chooseStorage: { model.chooseStorage($0, launcher: launcher) },
            sourceToRestore: value.sourceOff == true ? value.source.flatMap {
                $0.isEmpty ? nil : AskContextChips.sourceParts($0).app
            } : nil,
            restoreSource: { model.restoreCapturedContent(.source, launcher: launcher) },
            skills: model.installedSkills(),
            chosenSkills: value.skills,
            toggleSkill: { model.toggleSkill($0, launcher: launcher) },
            chooseSkills: { model.chooseSkills($0, launcher: launcher) }
        )
    }

    private var modelMenu: some View {
        AskModelMenu(library: model.modelLibrary, reference: Binding(
            get: { model.modelReference(launcher: launcher) },
            set: { model.selectModel($0, launcher: launcher) }
        ), disabled: active || (!launcher && (model.isBusy || model.isLoadingSelection)),
           hasImage: !launcher && model.hasConversationImages, compact: true,
           condensed: layout.condensedFooter,
           showsChevron: false,
           cloudAvailable: model.cloudAvailable(launcher: launcher),
           onManage: model.onOpenSettings.map { open in { open(.models) } },
           effort: Binding(get: { model.chosenReasoningEffort(launcher: launcher) },
                           set: { model.selectReasoningEffort($0, launcher: launcher) }))
        .opacity(Self.recordingDim(active))
        // In the launcher the model outranks the key hints, which shorten instead.
        .layoutPriority(launcher ? 1 : 0)
        .accessibilityIdentifier("ask.composer.model")
    }

    /// While the microphone is busy the settings and context recede, so the
    /// recording state is the one thing that reads.
    static func recordingDim(_ active: Bool) -> Double { active ? 0.4 : 1 }

    private var sourceRefreshHelp: String {
        if let name = model.launcherReplacementAppName {
            return L("ask.context.refresh.target", name)
        }
        return L("ask.context.refresh.hint")
    }

    private var contextItems: [AskContextItem] {
        let value = draft.wrappedValue
        let newConversation = launcher || model.selectedId == nil
        return AskContextChips.items(
            screenshot: screenshotState,
            source: value.source,
            sourceBundleID: value.sourceBundleID,
            selection: value.selection,
            selectionOff: value.selectionOff == true,
            // A temporary question carries no memory, so it offers none.
            memory: newConversation && !model.isTemporaryComposer(launcher: launcher) ? value.memory : nil,
            memoryOff: model.memorySwitchedOff(launcher: launcher),
            memoryPinned: !newConversation && model.selected?.memory?.isEmpty == false,
            pinnedMemory: newConversation ? nil : model.selected?.memory
        )
    }

    private var screenshotState: AskScreenshotState {
        let value = draft.wrappedValue
        let capability = model.screenshotCapability(launcher: launcher)
        if !capability.canAttach, let reason = capability.hint { return .unavailable(reason: reason) }
        if value.includeScreenshot, value.screenshot == nil, let warning = model.captureWarning {
            return .failed(permission: warning == L("ask.capture.permission"), message: warning)
        }
        return value.includeScreenshot ? .attached : .off
    }

    /// Selected text is the one context state shown on the bar, as the launcher's icon
    /// chip: accent while included, grey while left out, its text previewed on hover.
    @ViewBuilder private var selectionChip: some View {
        if let item = AskContextChips.launcherItems(contextItems).first(where: { $0.kind == .selection }) {
            AskIconChip(item: item, action: selectionToggle, selection: draft.wrappedValue.selection)
                .disabled(model.capturing)
                // A switch never shrinks away: shorter hints and the model name give way first.
                .fixedSize()
                .layoutPriority(1)
                .accessibilityIdentifier("ask.context.selection.toggle")
        }
    }

    private var screenshotToggleAction: (() -> Void)? {
        if draft.wrappedValue.includeScreenshot { return { remove(.screenshot) } }
        return screenshotAction
    }

    private var screenshotAction: (() -> Void)? {
        if model.screenshotFeatureDisabled {
            return draft.wrappedValue.includeScreenshot && draft.wrappedValue.screenshot != nil
                ? { remove(.screenshot) } : nil
        }
        switch screenshotState {
        case .unavailable: return nil
        case .attached: return { remove(.screenshot) }
        case .off:
            if model.capturing && draft.wrappedValue.screenshot == nil { return nil }
            return {
                model.restoreCapturedContent(.screenshot, launcher: launcher)
                if draft.wrappedValue.screenshot == nil {
                    Task { await model.refreshScreenshot(launcher: launcher) }
                }
            }
        case let .failed(permission, _):
            if !permission && model.capturing { return nil }
            return {
                if permission {
                    model.openScreenCaptureSettings()
                } else {
                    Task { await model.refreshScreenshot(launcher: launcher) }
                }
            }
        }
    }

    /// Memory switches off and on without being discarded, for a new question
    /// and for a follow-up on the memory pinned to the conversation.
    private func memoryToggle() { model.toggleMemory(launcher: launcher) }

    private func selectionToggle() {
        if draft.wrappedValue.selectionOff == true {
            model.restoreCapturedContent(.selection, launcher: launcher)
        } else {
            model.removeCapturedContent(.selection, launcher: launcher)
        }
    }

    private func remove(_ kind: AskContextItem.Kind) {
        switch kind {
        case .screenshot: model.removeCapturedContent(.screenshot, launcher: launcher)
        case .selection: model.removeCapturedContent(.selection, launcher: launcher)
        case .source: model.removeCapturedContent(.source, launcher: launcher)
        case .memory: model.toggleMemory(launcher: launcher)
        }
    }

    private var voiceStatus: some View {
        // Reserve the largest localized label even while idle, so actions never move.
        HStack(spacing: 7) {
            if listening { AskWaveform() }
            ZStack(alignment: .trailing) {
                Text(L("ask.voice.listening")).hidden()
                Text(L("ask.voice.transcribing")).hidden()
                if active { Text(L(listening ? "ask.voice.listening" : "ask.voice.transcribing")) }
            }
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(listening ? AskTheme.accent : StudioTheme.textSecondary)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(active ? L(listening ? "ask.voice.listening" : "ask.voice.transcribing") : "")
        .accessibilityHidden(!active)
    }

    private var desiredLauncherHeight: CGFloat {
        // Confirmations ride in the footer, so only notice rows add height.
        let banners = noticeRows + (submissionIssue.map { $0.offersModels || $0.offersSignIn ? 3 : 1 } ?? 0)
        let commands = launcher && paletteOpen ? AskCommandPaletteView.height(for: palette) + 10 : 0
        // Recording shows its panel in the results' place, at least as tall as they were.
        let recording = launcher && active
        let quick = !recording && !showsLauncherSuggestions && pluginDisplay == nil ? resultsHeight : 0
        let panel = recording ? voicePanelHeight : 0
        let keyword = !recording ? pluginHeight : 0
        if launcher {
            return AskMetrics.launcherHeight(editor: editorHeight, banners: 0)
                + supplementalHeight + commands + quick + panel + keyword
                + (!recording && showsLauncherSuggestions ? homeHeight : 0)
                - layout.footerHeight + launcherBottomBarHeight
        }
        return AskMetrics.launcherHeight(editor: editorHeight, banners: banners,
                                                 suggestions: !recording && showsLauncherSuggestions ? homeHeight : 0,
                                                 attachments: showsStrip,
                                                 attachmentHeight: attachmentHeight) + commands + quick + panel + keyword
    }

    private func reportHeight() {
        let height = launcher ? launcherTargetHeight : desiredLauncherHeight
        // Other layout preferences may change with the first edit too. Hold the
        // native frame until the first search batch instead of resizing an empty list.
        if launcher, !model.launcherHistoryMode, quickSearch.isVisible, draft.wrappedValue.hasText,
           !active, !launcherCollapsed, !paletteOpen,
           !contextPanelOpen, pluginDisplay == nil, !showsStrip,
           (draft.wrappedValue.references ?? []).isEmpty, presentedQuickResults == nil,
           quickSearch.isSearching || !quickSearch.isCurrent(text: draft.wrappedValue.text),
           let current = model.launcherViewport.height ?? availableHeight.map({ $0 + AskMetrics.launcherGutter * 2 }),
           height < current { return }
        onHeightChange(height)
        if launcher {
            onWindowHeightChange(height)
        }
    }
}

/// Redraws content shown outside the composer (a glass menu) as the model changes.
struct AskObservedContent<Model: ObservableObject, Content: View>: View {
    @ObservedObject var model: Model
    @ViewBuilder var content: () -> Content

    var body: some View { content() }
}

private struct AskComposerWidth: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct AskComposerSupplementalHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct AskComposerHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct AskContextPreview: View {
    @Binding var draft: AskDraft
    var capturing = false
    var warning: String?
    var recapture: () -> Void
    var remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("ask.context.screen.full")).font(.system(size: 13, weight: .semibold))
            Text(L("ask.context.screen.scope")).font(.system(size: 12)).foregroundStyle(StudioTheme.textSecondary)
            if let date = draft.capturedAt { Text(date, style: .time).font(.system(size: 11)).foregroundStyle(StudioTheme.textTertiary) }
            if draft.includeScreenshot, let dataURL = draft.screenshot {
                AskContextImagePreview(source: dataURL).frame(maxHeight: 230)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                HStack(spacing: 8) {
                    Button(L("ask.capture.refresh"), action: recapture).disabled(capturing)
                    Button(L("ask.remove"), action: remove)
                }
            }
            if let warning {
                Text(warning).font(.system(size: 11)).foregroundStyle(StudioTheme.warning)
                    .accessibilityIdentifier("ask.context.screenshot.warning")
            }
            Text(L("ask.context.notice")).font(.system(size: 11)).foregroundStyle(StudioTheme.textTertiary)
        }
        .padding(18)
        .frame(width: 400)
    }
}
