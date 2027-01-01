import Foundation

/// The launcher's home: what it offers before anything is typed (`AskLauncherHome`).
extension AskConversationModel {
    func launcherHome(now: Date = Date()) -> [AskLauncherHome.Section] {
        AskLauncherHome.build(launcherHomeContext(now: now))
    }

    /// The home as the open launcher shows it. Its renders share one read of
    /// screen recording access per presentation: the home is rebuilt as the
    /// input is cleared, and each read is synchronous TCC IPC. Opening the
    /// launcher again, and every capture, read access afresh.
    func presentedLauncherHome(now: Date = Date()) -> [AskLauncherHome.Section] {
        AskLauncherHome.build(launcherHomeContext(now: now, permissions: launcherCapturePermissions))
    }

    func launcherHomeContext(now: Date = Date(), permissions shared: AskCapturePermissionSnapshot? = nil)
        -> AskLauncherHome.Context {
        let draft = launcherDraft
        let language = AppLocalization.shared.language
        // One consistent read per capture plugin within this presentation snapshot. Repeated
        // keyword labels must not issue synchronous TCC IPC for every synonym and mode.
        // The next snapshot and actual capture plan still perform fresh permission checks.
        var permissions: [String: Bool] = [:]
        let presentation = launcherPresentationID
        func granted(_ id: String, read: @Sendable () -> Bool) -> Bool {
            if let shared { return shared.granted(id, presentation: presentation, read: read) }
            if let value = permissions[id] {
                return value
            }
            let value = read(); permissions[id] = value; return value
        }
        let keywords = launcherKeywords.filter(\.enabled).compactMap { keyword -> AskLauncherHome.KeywordChoice? in
            guard var plugin = plugins.plugin(for: keyword) else { return nil }
            if var capture = plugin as? AskScreenshotPlugin {
                let value = granted(capture.id, read: capture.isPermissionGranted)
                capture.isPermissionGranted = { value }; plugin = capture
            } else if var capture = plugin as? AskScreenshotTextPlugin {
                let value = granted(capture.id, read: capture.isPermissionGranted)
                capture.isPermissionGranted = { value }; plugin = capture
            }
            return .init(keyword: keyword, title: Self.chipTitle(plugin: plugin, keyword: keyword, language: language),
                         symbol: plugin.symbol)
        }
        let ids = keywords.map { $0.keyword.id }
        if Set(launcherHomeFallbackKeywordIDs) != Set(ids) {
            launcherHomeFallbackKeywordIDs = ids.shuffled()
        }
        // Source metadata the user switched off says nothing about where the question comes from.
        let source = draft.sentSource.map(AskContextChips.sourceParts)
        return AskLauncherHome.Context(
            selection: draft.sentSelection,
            sourceBundleID: source == nil ? nil : draft.sourceBundleID,
            windowTitle: source.map { AskLauncherContext.shortTitle(app: $0.app, window: $0.window) },
            keywords: keywords,
            usage: keywordUsage.usage.entries.mapValues { Double($0.count) },
            lastUsed: keywordUsage.usage.entries.mapValues(\.lastUsed),
            fallbackKeywordIDs: launcherHomeFallbackKeywordIDs,
            applications: quickAppsEnabled ? appIndex.applications() : [],
            // A temporary question starts a new conversation; resuming one is not what it offers.
            conversations: draft.temporary == true || chatFeatureDisabled ? [] : conversations,
            now: now
        )
    }

    /// What a keyword's chip says: "Translate", "Translate → Japanese", "Polish", "Google".
    static func chipTitle(plugin: any AskLauncherPlugin, keyword: AskKeyword, language: AppLanguage) -> String {
        let detail = plugin.chipDetail(for: keyword, language: language)?.trimmingCharacters(in: .whitespaces)
        guard let detail, !detail.isEmpty else { return plugin.title(for: keyword) }
        if plugin.id == AskTranslatePlugin.id, !AskTranslatePlugin.opensWordBook(keyword.options) {
            return plugin.title + " → " + detail
        }
        // "Screenshot · Full screen", "Screenshot · Needs permission": the detail qualifies, never replaces.
        if plugin.id == AskScreenshotPlugin.id || plugin.id == AskScreenshotTextPlugin.id {
            return plugin.title + " · " + detail
        }
        return detail
    }

    /// Enters a keyword from the home. `run` runs it on the selection at once, as
    /// Return would; a workflow chip can also run when it needs no input.
    @discardableResult
    func enterLauncherKeyword(_ keyword: AskKeyword, run: Bool) -> PluginActionOutcome {
        if let outcome = activateLauncherKeyword(keyword, preservingText: true) { return outcome }
        if !run, enterLauncherWorkflow(keyword, run: true) { return .stay }
        plugins.enter(keyword)
        if isNoteCaptureMode { launcherDraft.text = noteCaptureInput(launcherDraft.text) }
        plugins.update(text: launcherDraft.text, selection: launcherDraft.sentSelection,
                       language: AppLocalization.shared.language, runWhenPlanned: run)
        return .stay
    }

    /// Sends a home row's question with what the launcher captured.
    func askFromLauncherHome(_ question: String) {
        launcherDraft.text = question
        submitLauncher()
    }

    /// Opens a conversation from the home in the workspace window.
    func openConversationFromLauncher(_ id: String) {
        guard !chatFeatureDisabled else { return }
        guard FeatureProcess.owns(.chat) else {
            FeatureProcess.send(.init(destination: .chat, action: "selectChat", payload: Data(id.utf8))); return
        }
        onShowConversation?()
        Task { await select(id) }
    }
}

/// Screen recording access as one presentation of the launcher shows it.
@MainActor
final class AskCapturePermissionSnapshot {
    private var presentation: UUID?
    private var values: [String: Bool] = [:]

    func granted(_ id: String, presentation: UUID, read: () -> Bool) -> Bool {
        if self.presentation != presentation {
            self.presentation = presentation
            values = [:]
        }
        if let value = values[id] { return value }
        let value = read()
        values[id] = value
        return value
    }
}

// MARK: - Empty results

extension AskConversationModel {
    /// The keyword chips the home offers when it has nothing to list, ranked as the home ranks them.
    func presentedLauncherChips(now: Date = Date()) -> (chips: [AskLauncherHome.Chip], teaching: Bool) {
        AskLauncherHome.chips(launcherHomeContext(now: now, permissions: launcherCapturePermissions))
    }

    /// Where a search that found nothing can go instead (`AskLauncherNoMatch`).
    func launcherNoMatchDestinations(query: String) -> [AskLauncherNoMatch.Destination] {
        AskLauncherNoMatch.destinations(launcherHomeContext(permissions: launcherCapturePermissions).keywords,
                                        query: query)
    }

    /// Sends a starter from the context canvas with the draft's context.
    func askFromLauncherContext(_ starter: AskLauncherContextHome.Starter) {
        askFromLauncherHome(starter.prompt)
    }

    /// Takes every attachment off the launcher's question; the strip removes them one by one.
    func removeLauncherAttachments() {
        for attachment in launcherDraft.attachments ?? [] {
            removeAttachment(attachment.id, launcher: true)
        }
    }
}
