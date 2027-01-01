import Foundation
import SwiftUI

/// A capability the launcher runs on a piece of text, reached by keywords.
/// The launcher owns the interface, keys and states; a plugin only says what
/// it works on, when it runs and what it produces.
protocol AskLauncherPlugin: Sendable {
    var id: String { get }
    var title: String { get }
    /// SF Symbol for the keyword chip and the result card.
    var symbol: String { get }
    /// Tint for the keyword prefix; destructive commands use the danger color.
    var keywordColor: Color { get }
    var defaultKeywords: [AskKeyword] { get }
    /// What ⇥ changes, for the bottom bar ("Language"); nil when it changes nothing.
    var optionName: String? { get }
    /// Runs with nothing typed and nothing selected, like a workflow that shows the IP address.
    var runsWithoutInput: Bool { get }
    /// Whether captured text may supply the argument when the editor is empty.
    var usesSelectionInput: Bool { get }
    var preservesInputWhitespace: Bool { get }
    /// A lone keyword defaults to entering its local feature on Return.
    var entersOnReturn: Bool { get }
    /// What the editor says while the keyword is active.
    func placeholder(selectionLines: Int?) -> String
    /// The name a keyword is listed under, for keywords that do something other than the plugin's main action.
    func title(for keyword: AskKeyword) -> String
    /// Compact title in the input prefix; full capability names remain in settings and results.
    func inputChipTitle(for keyword: AskKeyword) -> String
    /// A keyword's preset for its chip, e.g. "Japanese" for `fyja`; nil for none.
    func chipDetail(for keyword: AskKeyword, language: AppLanguage) -> String?
    /// What running `request` will do, and whether it may run while typing.
    func plan(_ request: AskPluginRequest) async -> AskPluginPlan
    /// Runs the request. Plugins that produce text gradually report each step to
    /// `progress`, which the launcher shows while the run goes on.
    func run(_ request: AskPluginRequest, plan: AskPluginPlan, progress: @escaping AskPluginProgress) async throws -> AskPluginOutput
    /// The option ⇥ moves to: the next target language, say. Nil when there is none.
    func nextOptions(after plan: AskPluginPlan, request: AskPluginRequest, step: Int) -> [String: String]?
}

extension AskLauncherPlugin {
    func title(for _: AskKeyword) -> String { title }
    func inputChipTitle(for _: AskKeyword) -> String { title }
    var keywordColor: Color { AskTheme.accent }
    var optionName: String? { nil }
    var runsWithoutInput: Bool { false }
    var usesSelectionInput: Bool { true }
    var preservesInputWhitespace: Bool { false }
    var entersOnReturn: Bool { false }
}

/// Receives a result as it grows, on the main actor and in order.
typealias AskPluginProgress = @MainActor @Sendable (AskPluginOutput) -> Void

/// What a plugin is asked to work on.
struct AskPluginRequest: Equatable, Sendable {
    enum Origin: Equatable, Sendable {
        /// Typed after the keyword.
        case argument
        /// The selection the launcher captured, used when nothing was typed.
        case selection
    }

    var text: String
    var origin: Origin
    var keyword: AskKeyword
    /// The keyword's presets with the user's changes in this launcher (⇥, ⌘R) on top.
    var options: [String: String]
    var interfaceLanguage: AppLanguage
    /// The captured selection, whichever text the request works on. Plugins only
    /// hand it on after Return, as they do the selection itself.
    var selection: String?
    /// The keywords whose workflows started this run with `runKeyword`, first one
    /// first; empty when the user started it. Stops loops and deep chains.
    var chain: [String] = []

    /// Lines of selected text, for "translate the 2 selected lines".
    var lines: Int { text.split(separator: "\n", omittingEmptySubsequences: true).count }
}

/// A label on the result: "English → Simplified Chinese", an engine name.
struct AskPluginMeta: Equatable, Sendable {
    var text: String
    var emphasized = false
}

/// What a request will do before it runs.
struct AskPluginPlan: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        /// Cheap and private: run while typing, after a short pause.
        case live
        /// Waits for Return: selected text, models, anything that leaves the Mac.
        case onSubmit
    }

    var mode: Mode
    /// "Translate the 2 selected lines".
    var title: String
    var meta: [AskPluginMeta] = []
    /// Plugin-specific details the run needs, such as the languages chosen.
    var values: [String: String] = [:]
    /// What the keys do before anything runs. A plan with a Return action (open a
    /// search) does that instead of running; ⌘C may copy something (its link).
    var actions: [AskPluginAction] = []
    /// How long a live plan waits after the last keystroke; nil for the session's default.
    var debounce: Duration?

    func action(for shortcut: AskPluginAction.Shortcut) -> AskPluginAction? {
        actions.first { $0.shortcut == shortcut }
    }
}

/// Something done with a result. The same key means the same thing in every plugin.
struct AskPluginAction: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case killApp(AskKillAppTarget)
        case openApplication(AskAppEntry)
        case openChat
        case emoji(EmojiAction)
        case systemCommand(AskSystemCommand)
        case terminalCommand(TerminalCommandRequest)
        case terminalAutomationSettings
        case openSettings
        /// Opens the usage guide, searching for this text when it is not empty (`help 截图`).
        case openHelp(query: String)
        case configureTranslationModel
        case configureTranslation(AskTranslationProvider)
        case manageTranslationLanguages
        case downloadTranslationLanguages(source: String, target: String)
        case swapTranslation(String, source: String, target: String)
        case signIn
        case openConversation(String, account: String)
        case copy(String)
        case pasteClipboard(String)
        case copyClipboard(String)
        case previewClipboard(String)
        /// Writes into the app the launcher came from, over its selection when there is one.
        case writeBack(String)
        case speak(String, language: String)
        /// Runs again with these options added, e.g. a different engine.
        case rerun([String: String])
        case compare
        case askAI(String)
        /// Opens a link, such as a web search, and closes the launcher.
        case focusBrowserTab(AskBrowserTabTarget)
        case open(URL)
        /// File search actions retain the exact indexed passage and version.
        case fileAction(AskQuickAction, AskFileHit)
        /// Opens a file or folder in an application (by name or bundle id), like a project in an editor.
        case openIn(URL, application: String)
        /// Shows a file in Finder.
        case reveal(URL)
        /// Puts an image file on the clipboard, as an image.
        case copyImage(URL)
        /// Puts this text after the keyword and runs again: ⇥ on an item, or its `run` action.
        case runWith(String)
        /// Enters another keyword and waits for input, without carrying the directory query.
        case enterKeyword(String)
        /// Opens a workflow in the workflow editor, at a line of a file when known.
        case editWorkflow(id: String, path: String?, line: Int?)
        /// Opens the workflow editor and asks its assistant to fix what failed.
        case fixWorkflow(id: String, query: String, error: String)
        /// Stars or unstars a looked-up word in the word book (⌘S).
        case toggleStar(AskWordBookLookup)
        /// Opens the word book dialog, on this word when there is one (⌘B).
        case openWordBook(key: String?)
        /// Opens the word book and looks this word up there (`dict`).
        case lookUpInWordBook(String)
        /// Copies Markdown as rich text (HTML and RTF, with the source as plain text) and stays (⇧⌘C).
        case copyRich(String)
        /// Moves the result, even one still streaming, into a window of its own (⌘O).
        case openInWindow
        /// Saves the result to the notes, or takes it out again (⌘S).
        case toggleNote(AskNoteDraft)
        /// Opens the notes window, on this note when there is one (⌘B).
        case openNotes(id: UUID?)
        /// Opens a saved note in a result window (`nb` keyword).
        case openNote(UUID)
        /// Opens the notes window on a new note with this title (`nb text`).
        case createNote(String)
        /// Closes the launcher, then starts a screenshot (`jt` keyword); with a follow-up, the
        /// chosen region goes straight to it (`ocr`, `jtai`).
        case capture(mode: ScreenshotMode, followUp: ScreenshotFollowUp? = nil)
        /// Does something with the screenshot waiting in the launcher, such as asking the AI about it.
        case screenshotFollowUp(ScreenshotFollowUp)
        /// Closes the launcher, then edits the newest copied image, or opens the stitch panel (`bj`, `pj`).
        case openImages(stitch: Bool)
        /// Translates this text with the translation keyword, in the launcher.
        case translate(String)
    }

    enum Shortcut: Equatable, Sendable {
        case enter, optionEnter, commandR, commandD, commandC, shiftCommandC, commandE, commandS, commandB, commandO
        /// The other way to run a terminal command; elsewhere ⌘↩ asks the AI.
        case commandEnter
        /// ⇥ on a result whose plugin has no options to cycle through.
        case tab
    }

    /// What ⌘↩ does: asks the AI, about text or about a screenshot.
    var asksAI: Bool {
        switch kind {
        case .askAI, .screenshotFollowUp(.askAI): true
        default: false
        }
    }

    var wordCardQuestion = false
    var kind: Kind
    var title: String
    var symbol: String
    var shortcut: Shortcut?
}

/// One row of a result list (a workflow's `{"items": …}`), with what its keys do.
struct AskPluginItem: Equatable, Sendable, Identifiable {
    enum Icon: Equatable, Sendable {
        case symbol(String)
        /// A bundled built-in feature icon, resolved by the visible view.
        case feature(String)
        case image(URL)
        /// The Finder icon of a file or folder.
        case fileIcon(URL)
        /// The icon of a type, such as `public.folder`.
        case fileType(String)
        /// Resolved only by the media child when a visible, authorized row requests it.
        case application(String)
        /// Loaded asynchronously from the website's origin, with a browser icon fallback.
        case websiteIcon(URL, fallback: URL?, application: String? = nil)
    }

    var id: String
    var title: String
    var subtitle = ""
    /// Critical values such as a reminder time need the same contrast as the title.
    var subtitleEmphasized = false
    var icon: Icon?
    /// False: shown, never acted on.
    var valid = true
    /// What ⇥ completes to.
    var autocomplete: String?
    /// Return, ⌥↩ and ⌘C for this row, and asking the AI about it.
    var actions: [AskPluginAction] = []
    /// A short tag after the title, e.g. "Content match".
    var badge: String?
    /// A matched passage on its own line below the subtitle; such rows are taller.
    var excerpt: String?
    /// File-mode results retain their real selection and content-match location for the side preview.
    var fileHit: AskFileHit?
}

/// An image to show as a result: a file on this Mac and its size in points.
struct AskPluginImage: Equatable, Sendable, Hashable {
    var url: URL
    var width: Double
    var height: Double
    var digest: String? = nil
}

/// A plugin's result, shown as a text card. Plugins that only act (open a search)
/// put their actions on the plan instead and never produce one.
struct AskPluginOutput: Equatable, Sendable {
    var body: String
    /// A bounded failure category for partial results that still render successfully.
    var analyticsFailureKind: String? = nil
    var original: String
    var meta: [AskPluginMeta]
    /// Where the result came from: "On this Mac", "AI · model".
    var source: String
    var sourceIsAI = false
    /// A line under the text, e.g. why the AI was used.
    var note: String?
    var actions: [AskPluginAction]
    /// A dictionary entry shown in place of `body`, which then holds its one-line summary.
    var wordCard: AskWordCard?
    var translation: AskTranslationStack?
    /// The run did what it was for (a workflow that opens something): the launcher closes.
    var dismisses = false
    /// What a workflow does after the run: copy, notify, open… (`AskWorkflowActionRunner`).
    var followUp: AskWorkflowFollowUp?
    /// `body` is Markdown, drawn as Ask draws answers.
    var markdown = false
    /// An image shown in place of `body`, which then holds what the script printed (its path).
    var image: AskPluginImage?
    /// A list to choose from instead of text; `body` then holds the titles.
    var items: [AskPluginItem] = []
    /// The chosen row; the arrows move it.
    var selectedItem = 0
    /// Run again after this many seconds while the result is shown.
    var rerunAfter: Double?
    /// Options for the next run (a workflow's `variables`).
    var variables: [String: String] = [:]
    /// A word or phrase the translation plugin looked up, for the word book.
    var wordBook: AskWordBookLookup?
    /// The lookup goes into the word book as soon as it shows (the user pressed Return
    /// for it); otherwise only once it settles: used, or shown a while (`AskPluginSession`).
    var recordsAtOnce = false
    /// Whether the looked-up word is starred; nil when it cannot be.
    var starred: Bool?
    var emoji: EmojiPresentation?
    /// The app-only keyword presents its items as a grid.
    var applicationGrid = false
    /// A short fact beside the source, such as how often the word was looked up.
    var detail: String?

    func filteringActions(_ permits: (AskPluginAction) -> Bool) -> Self {
        var visible = self
        visible.actions = actions.filter(permits)
        for index in visible.items.indices {
            visible.items[index].actions = items[index].actions.filter(permits)
        }
        return visible
    }

    var selected: AskPluginItem? {
        items.indices.contains(selectedItem) && items[selectedItem].valid ? items[selectedItem] : nil
    }

    var selectableIndices: [Int] { items.indices.filter { items[$0].valid } }

    /// What a key does. With a list it is the chosen row's (Return, ⌥↩, ⌘C), and
    /// the result's for the rest (⌘R, ⌘E).
    func action(for shortcut: AskPluginAction.Shortcut) -> AskPluginAction? {
        if let translation {
            if shortcut == .enter { return actions.first { $0.shortcut == .enter } }
            let selected = translation.results.indices.contains(selectedItem) ? translation.results[selectedItem] : nil
            if shortcut == .optionEnter, let selected, selected.card == nil || selected.card?.translatedText != nil,
               let text = selected.completedText {
                return actions.first { $0.shortcut == .optionEnter && $0.kind == .writeBack(text) }
                    ?? AskTranslatePlugin.insertAction(text, replaces: translation.replacesSelection)
            }
            if shortcut == .commandC, let text = selected?.completedText { return AskTranslatePlugin.copyAction(text, shortcut: .commandC) }
            if shortcut == .commandR, let selected, selected.service.isAI { return AskTranslatePlugin.regenerateAction(selected.id) }
            if [.optionEnter, .commandC].contains(shortcut) { return nil }
            return actions.first { $0.shortcut == shortcut }
        }
        if !items.isEmpty {
            if let action = selected?.actions.first(where: { $0.shortcut == shortcut }) { return action }
            return [.enter, .optionEnter, .commandC].contains(shortcut) ? nil
                : actions.first { $0.shortcut == shortcut }
        }
        return actions.first { $0.shortcut == shortcut }
            // ⌘C copies the result without closing, unless the plugin says otherwise.
            ?? (shortcut == .commandC ? AskPluginAction(kind: .copy(body), title: L("ask.plugin.action.copy"),
                                                        symbol: "doc.on.doc", shortcut: .commandC) : nil)
    }

    /// What ⌘↩ asks the AI: about the chosen row, or the whole result.
    var askAIAction: AskPluginAction? {
        selected?.actions.first(where: \.asksAI) ?? actions.first(where: \.asksAI)
    }
}

/// Permission setup is a neutral guided state with a visible primary action.
struct AskPluginPermission: Equatable, Sendable {
    var title: String
    var icon: String
    var inputTitle: String? = nil
    var inputPlaceholder: String? = nil
}

/// A failure to show in the card, with what can be done about it.
struct AskPluginFailure: Error, Equatable, Sendable {
    var message: String
    var retry: Bool = true
    /// What the failure card offers besides retrying, such as editing the workflow.
    var actions: [AskPluginAction] = []
    /// What a workflow does after a failed run, such as a notification.
    var followUp: AskWorkflowFollowUp?
    var permission: AskPluginPermission?

    func action(for shortcut: AskPluginAction.Shortcut) -> AskPluginAction? {
        actions.first { $0.shortcut == shortcut }
    }

    /// What ⌘↩ does on the failure card, if it offers asking the AI.
    var askAIAction: AskPluginAction? {
        actions.first(where: \.asksAI)
    }

    func filteringActions(_ permits: (AskPluginAction) -> Bool) -> Self {
        var visible = self
        visible.actions = actions.filter(permits)
        return visible
    }

    static func presenting(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        let requiresSignIn: Bool = switch error {
        case TypefluxCloudLLMError.notLoggedIn, TypefluxOfficialASRError.notLoggedIn,
             TypefluxOfficialASRRoutingError.unauthorized: true
        default: false
        }
        return Self(message: error.localizedDescription, retry: !requiresSignIn,
                    actions: requiresSignIn ? [.init(kind: .signIn, title: L("ask.submission.signIn"),
                                                     symbol: "person.crop.circle", shortcut: .enter)] : [])
    }
}
