import Foundation

extension AskConversationModel {
    /// What decides the launcher's searchable keyword entries.
    struct LauncherSearchEntriesKey: Equatable {
        var language: AppLanguage
        var presentation: UUID
        var keywords: [AskKeyword]
        var available: [AskKeyword]
        var workflows: [AskWorkflow]
        var secondLanguage: String?
        var windowsEnabled: Bool
        var windowHotkeys: [WindowAction: HotkeyBinding]
    }

    /// `launcherSearchEntries(language:)` for typing. Building the directory reads
    /// screen recording access for each capture keyword, which is synchronous TCC
    /// IPC; doing that for every keystroke made typing lag. The entries are kept
    /// until a keyword, workflow or language changes, and each presentation of the
    /// launcher reads access again.
    func typingLauncherSearchEntries(language: AppLanguage) -> [AskLauncherSearchEntry] {
        let settings = modelLibrary.settings
        let workflows = workflows?.workflows ?? []
        let key = LauncherSearchEntriesKey(language: language, presentation: launcherPresentationID,
                                           keywords: settings.effectiveAskLauncherKeywords(reserving: workflows),
                                           available: plugins.availableKeywords, workflows: workflows,
                                           secondLanguage: settings.askTranslationSecondLanguage,
                                           windowsEnabled: settings.windowManagementEnabled,
                                           windowHotkeys: settings.windowHotkeys)
        if let cached = launcherSearchEntriesCache, cached.key == key { return cached.entries }
        let entries = launcherSearchEntries(language: language)
        launcherSearchEntriesCache = (key, entries)
        return entries
    }

    func launcherSearchEntries(language: AppLanguage) -> [AskLauncherSearchEntry] {
        var entries = launcherKeywordDirectory(language: language).filter(\.canEnter).map {
            AskLauncherSearchEntry(keyword: $0.keyword, title: $0.title, detail: $0.detail, symbol: $0.symbol,
                                   command: AskSystemCommand(pluginID: $0.keyword.pluginID),
                                   alternateNames: [$0.keyword.options[AskWorkflowPlugin.titleOption]]
                                       .compactMap(\.self))
        }
        for command in AskSystemCommand.allCases where !entries.contains(where: { $0.command == command }) {
            entries.append(.init(keyword: .init(keyword: "", pluginID: command.id), title: command.title,
                                 detail: L("ask.system.title"), symbol: command.symbol, command: command))
        }
        let settings = modelLibrary.settings
        if settings.windowManagementEnabled {
            let bindings = settings.windowHotkeys
            let strings = AppLocalization.shared
            for action in WindowAction.allCases {
                let aliases: [AppLanguage] = [.english, .simplifiedChinese, .traditionalChinese]
                entries.append(.init(keyword: .init(keyword: "", pluginID: action.id),
                                     title: strings.string(action.id, in: language),
                                     detail: strings.string("window.title", in: language), symbol: "macwindow",
                                     alternateNames: aliases.map { strings.string(action.id, in: $0) },
                                     shortcutLabel: bindings[action].map(HotkeyFormat.display)))
            }
        }
        return entries
    }

    /// Explicit activation skips an empty input page for navigation and capture commands.
    func launcherImmediateAction(_ keyword: AskKeyword, query: String = "") -> AskPluginAction? {
        let kind: AskPluginAction.Kind
        switch keyword.pluginID {
        case AskOpenChatPlugin.id: kind = .openChat
        case AskSettingsPlugin.id: kind = .openSettings
        case AskHelpPlugin.id: kind = .openHelp(query: query)
        case AskNotesPlugin.id where AskNotesPlugin.opensWindow(keyword): kind = .openNotes(id: nil)
        case AskTranslatePlugin.id
            where AskTranslatePlugin.opensWordBook(keyword.options): kind = .openWordBook(key: nil)
        case AskImageEditPlugin.id where AskImageEditPlugin.stitches(keyword.options): kind = .openImages(stitch: true)
        default:
            if AskScreenshotPlugin.startsCapture(keyword) {
                kind = AskScreenshotPlugin.captureKind(for: keyword)
            } else if let command = AskSystemCommand(pluginID: keyword.pluginID) {
                kind = .systemCommand(command)
            } else { return nil }
        }
        return .init(kind: kind, title: "", symbol: "")
    }

    /// Keep the visible source unchanged while the destination starts. Search labels
    /// are removed from a copy of the handoff draft, never by entering a plugin page.
    func activateLauncherKeyword(_ keyword: AskKeyword, preservingText: Bool = false) -> PluginActionOutcome? {
        guard let action = launcherImmediateAction(keyword, query: preservingText ? launcherDraft.text : "") else { return nil }
        if case .openChat = action.kind {
            let source = launcherDraft, sourceKeyword = plugins.keyword
            var incoming = source
            if !preservingText { incoming.text = "" }
            Task {
                guard launcherDraft == source, plugins.keyword == sourceKeyword else { return }
                await openChatFromLauncher(incomingDraft: incoming)
            }
            return .stay
        }
        return performPluginAction(action)
    }

    /// Navigation and capture have no input step, including when selected with Tab.
    func launcherOpensOnSelection(_ keyword: AskKeyword) -> Bool {
        AskSystemCommand(pluginID: keyword.pluginID) == nil && launcherImmediateAction(keyword) != nil
    }

    /// Tab completes input-driven features; navigation and capture open immediately.
    @discardableResult
    func enterLauncherSearchEntry(_ entry: AskLauncherSearchEntry, run: Bool = false) -> PluginActionOutcome {
        guard let current = launcherSearchEntries(language: AppLocalization.shared.language).first(where: { $0.id == entry.id })
        else { return .stay }
        if let action = current.windowAction {
            guard let windowManager else { return .stay }
            let target = launcherWindowTarget
            finishPluginResult()
            windowManager.perform(action, launcherTarget: target)
            return .close
        }
        return enterSelectedLauncherKeyword(current.keyword, run: run)
    }

    func enterSelectedLauncherKeyword(_ keyword: AskKeyword, run: Bool) -> PluginActionOutcome {
        if run || launcherOpensOnSelection(keyword), let outcome = activateLauncherKeyword(keyword) { return outcome }
        if enterLauncherWorkflow(keyword, run: run) { return .stay }
        let listsAtOnce = [
            AskAppSearchPlugin.id, AskKillAppPlugin.id, AskPrefixPlugin.id, AskHistoryPlugin.id, AskClipboardPlugin.id, AskNotesPlugin.id,
            AskBrowserSearchPlugin.tabsID, AskBrowserSearchPlugin.bookmarksID, AskEmojiPlugin.id,
            AskAppleProductivitySearchPlugin.notesID, AskAppleProductivitySearchPlugin.remindersID,
            AskCalendarPlugin.id, AskWorldClockPlugin.id, AskSystemMonitorPlugin.id, AskSystemInfoPlugin.id
        ]
        let showsState = AskSystemCommand(pluginID: keyword.pluginID)?.isPowerControl == true
        if showsState { powerControl.reset() }
        plugins.enter(keyword, waitingForInput: !listsAtOnce.contains(keyword.pluginID) && !showsState)
        launcherDraft.text = noteCaptureInput("")
        plugins.update(text: launcherDraft.text, selection: launcherDraft.sentSelection,
                       language: AppLocalization.shared.language)
        return .stay
    }

    /// A selected workflow with a useful empty-input result needs only one Return.
    /// Workflows requiring text and Tab completion keep waiting for input.
    @discardableResult
    func enterLauncherWorkflow(_ keyword: AskKeyword, run: Bool) -> Bool {
        guard let workflow = plugins.plugin(for: keyword) as? AskWorkflowPlugin else { return false }
        let runNow = run && workflow.runsWithoutInput
        plugins.enter(keyword, waitingForInput: !runNow)
        launcherDraft.text = ""
        plugins.update(text: "", selection: launcherDraft.sentSelection, language: AppLocalization.shared.language,
                       runWhenPlanned: runNow)
        return true
    }

    /// Enters the directory even when Return precedes the view's keyword hint update.
    @discardableResult
    func enterKeywordDirectoryFromLauncher() -> Bool {
        enterLauncherKeywordFromText(pluginID: AskPrefixPlugin.id)
    }

    @discardableResult
    func enterLauncherKeywordFromText(pluginID: String) -> Bool {
        guard !plugins.isActive else { return false }
        let keyword: AskKeyword, argument: String
        switch AskKeywordMatcher.match(launcherDraft.text, keywords: plugins.availableKeywords) {
        case let .hint(found): keyword = found; argument = ""
        case let .active(found, text): keyword = found; argument = text
        case nil: return false
        }
        guard keyword.pluginID == pluginID else { return false }
        plugins.enter(keyword)
        launcherDraft.text = noteCaptureInput(argument)
        plugins.update(text: launcherDraft.text, selection: launcherDraft.sentSelection,
                       language: AppLocalization.shared.language)
        return true
    }

    /// A copy of `plugin` for labels: capture plugins answer from this
    /// presentation's read of screen recording access (synchronous TCC IPC)
    /// instead of reading it for each keyword. The registry keeps the original,
    /// so a capture still checks access when it runs.
    func launcherLabelPlugin(_ plugin: any AskLauncherPlugin) -> any AskLauncherPlugin {
        let snapshot = launcherCapturePermissions, presentation = launcherPresentationID
        if var capture = plugin as? AskScreenshotPlugin {
            let value = snapshot.granted(capture.id, presentation: presentation, read: capture.isPermissionGranted)
            capture.isPermissionGranted = { value }
            return capture
        }
        if var capture = plugin as? AskScreenshotTextPlugin {
            let value = snapshot.granted(capture.id, presentation: presentation, read: capture.isPermissionGranted)
            capture.isPermissionGranted = { value }
            return capture
        }
        return plugin
    }

    /// Reads the live settings and installed manifests, including disabled workflows.
    func launcherKeywordDirectory(language: AppLanguage) -> [AskPrefixPlugin.Entry] {
        let settings = modelLibrary.settings
        let keywords = settings.effectiveAskLauncherKeywords(reserving: workflows?.workflows ?? [])
        var entries = keywords.compactMap { keyword -> AskPrefixPlugin.Entry? in
            guard let plugin = plugins.plugin(for: keyword).map(launcherLabelPlugin) else { return nil }
            let title = Self.chipTitle(plugin: plugin, keyword: keyword, language: language)
            let summary = AskKeywordListPresentation.summary(
                of: keyword, interface: language,
                secondLanguage: settings.askTranslationSecondLanguage ?? AskTranslationLanguages.defaultSecond(for: language)
            )
            let detail = keyword.pluginID == AskNotesPlugin.id
                ? L(AskNotesPlugin.opensWindow(keyword) ? "ask.notes.openWindow.detail" : "ask.notes.placeholder")
                : keyword.pluginID == AskCalendarPlugin.id
                ? AskCalendarPlugin.summary(language: language)
                : keyword.pluginID == AskWorldClockPlugin.id
                ? AskWorldClockPlugin.summary(options: keyword.options, language: language)
                : keyword.pluginID == AskTerminalCommandPlugin.id ? L("ask.settings.keywords.kind.terminal.hint") : summary
            return AskPrefixPlugin.Entry(keyword: keyword, title: title, detail: detail, symbol: plugin.symbol,
                                         badge: powerControlBadge(for: keyword))
        }
        let available = plugins.availableKeywords
        for workflow in workflows?.workflows ?? [] {
            let plugin = AskWorkflowPlugin(workflow: workflow)
            for var keyword in plugin.defaultKeywords {
                keyword.enabled = workflow.status != .disabled
                let reachable = available.contains { $0.id == keyword.id && $0.pluginID == keyword.pluginID }
                let detail = [plugin.chipDetail(for: keyword, language: language), workflow.manifest?.description]
                    .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
                entries.append(AskPrefixPlugin.Entry(
                    keyword: keyword, title: plugin.title, detail: detail, symbol: plugin.symbol,
                    unavailableReason: keyword.enabled && !reachable ? L("ask.plugin.prefix.unavailable") : nil
                ))
            }
        }
        return entries
    }
}

extension AskConversationModel {
    /// "On · 42 min left" for Keep Awake and Lock Keyboard in the directory; nil for other keywords.
    func powerControlBadge(for keyword: AskKeyword, at date: Date = Date()) -> String? {
        guard let command = AskSystemCommand(pluginID: keyword.pluginID), command.isPowerControl else { return nil }
        return PowerControlStatusBadge.status(command, keepAwake: keepAwake.session, keyboardLock: keyboardLock.session,
                                              at: date).text
    }
}
