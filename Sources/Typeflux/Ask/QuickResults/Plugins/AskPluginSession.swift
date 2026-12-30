import Foundation

/// The launcher's keyword mode: which keyword is active, what its plugin would
/// work on, and where its run stands. It publishes only real changes, so typing
/// does not re-render the launcher more than it must.
///
///     waiting ─text─▶ ready ─Return─▶ running ─▶ done / failed
///                       └── live plugins go straight to running
///     done ─edit─▶ the old result stays, dimmed, until the next one arrives
///     running ─progress─▶ the growing result (`partial`) replaces the dimmed one
@MainActor
final class AskPluginSession: ObservableObject {
    enum Phase: Equatable {
        /// Nothing to work on: no text after the keyword and no selection.
        case waiting
        /// Planned, waiting for Return.
        case ready(AskPluginPlan)
        case running(AskPluginPlan)
        case done(AskPluginPlan, AskPluginOutput)
        case failed(AskPluginPlan, AskPluginFailure)
    }

    /// Only the keyword was typed: offer it.
    @Published private(set) var hint: AskKeyword?
    /// The keyword shown as a chip; its text has left the editor.
    @Published private(set) var keyword: AskKeyword?
    @Published private(set) var phase: Phase = .waiting {
        didSet { if !isRunning { set(\.partial, nil) } }
    }
    /// The result so far while a streaming run goes on.
    @Published private(set) var partial: AskPluginOutput?
    /// The last result while a newer one is on its way, drawn dimmed.
    @Published private(set) var previous: AskPluginOutput?
    @Published private(set) var request: AskPluginRequest?
    /// ⌘D shows the original above the result.
    @Published var comparing = false

    private var plugins: [String: any AskLauncherPlugin]
    private var keywords: () -> [AskKeyword]
    private var overrides: [String: String] = [:]
    /// The request the shown plan was made for; the text may have moved on since.
    private var plannedFor: AskPluginRequest?
    /// Return came while the plan for the latest text was still being made.
    private var pendingRun = false
    /// A directory choice waits for typed input or an explicit second Return.
    private var waitingForInput = false
    private var generation = 0
    /// Async persistence may only update the result that admitted it.
    var resultGeneration: Int { generation }
    private var task: Task<Void, Never>?
    /// The keywords that led here with `runKeyword`, and the text the last one put in.
    private var chained: (keywords: [String], text: String)?
    /// How long a live plugin waits after the last keystroke.
    var debounce: Duration = .milliseconds(250)
    /// Keeps looked-up words in the word book; nil keeps nothing.
    var recordWordBook: (@MainActor (AskWordBookLookup) -> Void)?
    /// A new keyword mode began: the word book counts every word again.
    var beginWordBookSession: (@MainActor () -> Void)?
    var analytics = FeatureUsageAnalytics()
    private var recordedLiveUse = false
    private var analyticsRuns: [Int: FeatureUsageAnalytics.Run] = [:]
    /// A keyword was entered, typed or chosen: the launcher counts it to offer it later.
    var onActivate: (@MainActor (AskKeyword) -> Void)?
    var onRunInput: (@MainActor (AskKeyword, String, String) -> Void)?
    var launcherIconCache: AskLauncherIconCache?
    /// A result shown this long counts as looked up when keyword mode ends.
    var settleDelay: TimeInterval = 1.5
    var clock: () -> Date = Date.init
    /// When the shown result arrived.
    private var shownAt: Date?
    /// Runs moved to a result window (⌘O), by generation: they report there instead of here.
    private var handoffSinks: [Int: AskPluginHandoff.Sink] = [:]
    /// ⌘S while the result streams: it is saved to the notes once it is done.
    @Published private(set) var savesNoteWhenDone = false
    /// Saves a finished result whose ⌘S came while it streamed.
    var saveNoteWhenDone: (@MainActor (AskPluginOutput) -> Void)?

    init(plugins: [any AskLauncherPlugin], keywords: @escaping () -> [AskKeyword]) {
        self.plugins = Dictionary(plugins.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.keywords = keywords
    }

    /// Swaps in a new set of plugins (workflows were added or changed). A keyword
    /// whose plugin is gone leaves keyword mode.
    func replacePlugins(_ replacement: [any AskLauncherPlugin]) {
        plugins = Dictionary(replacement.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let keyword, plugins[keyword.pluginID] == nil { deactivate() }
        if let hint, plugins[hint.pluginID] == nil { set(\.hint, nil) }
    }

    var plugin: (any AskLauncherPlugin)? { keyword.flatMap(plugin(for:)) }

    /// The active plugin's name for the keyword in use: a keyword can do something other than the
    /// plugin's main action.
    var activeTitle: String? {
        guard let plugin, let keyword else { return nil }
        return plugin.title(for: keyword)
    }

    func plugin(for keyword: AskKeyword) -> (any AskLauncherPlugin)? { plugins[keyword.pluginID] }
    var isActive: Bool { keyword != nil }
    var output: AskPluginOutput? { if case let .done(_, output) = phase { output } else { nil } }
    var failure: AskPluginFailure? { if case let .failed(_, failure) = phase { failure } else { nil } }
    var isRunning: Bool { if case .running = phase { true } else { false } }

    /// Keywords whose plugin exists, for matching.
    var availableKeywords: [AskKeyword] { keywords().filter { plugins[$0.pluginID] != nil } }

    // MARK: - Keyword

    /// Looks for a keyword at the start of `text` while none is active. Returns
    /// the argument when one became active, so the editor keeps only that.
    func detect(in text: String) -> String? {
        guard keyword == nil else { return nil }
        switch AskKeywordMatcher.match(text, keywords: availableKeywords) {
        case let .active(found, argument):
            set(\.hint, nil)
            activate(found)
            return argument
        case let .hint(found):
            set(\.hint, found)
        case nil:
            set(\.hint, nil)
        }
        return nil
    }

    /// Enters the hinted keyword (⇥ on the hint).
    func acceptHint() -> Bool {
        guard let hint else { return false }
        set(\.hint, nil)
        activate(hint)
        return true
    }

    /// Enters a keyword chosen in the `/` palette, leaving any other first.
    func enter(_ chosen: AskKeyword, waitingForInput: Bool = false) {
        guard plugin(for: chosen) != nil else { return }
        deactivate()
        set(\.hint, nil)
        activate(chosen)
        self.waitingForInput = waitingForInput
    }

    private func activate(_ found: AskKeyword) {
        recordedLiveUse = false
        (plugin(for: found) as? AskTranslatePlugin)?.fanout?.reset()
        overrides = [:]
        chained = nil
        waitingForInput = false
        beginWordBookSession?()
        analytics.event(.keyword, "activated", properties: analyticsProperties(for: found))
        onActivate?(found)
        set(\.keyword, found)
        set(\.phase, .waiting)
    }

    /// Leaves keyword mode, returning the text to put back in the editor: the
    /// keyword (⌫ on an empty argument) or the keyword and its argument (closing).
    @discardableResult
    func deactivate(argument: String = "") -> String? {
        guard let keyword else { return nil }
        if let shownAt, clock().timeIntervalSince(shownAt) >= settleDelay { settleWordBook() }
        cancel()
        self.keyword = nil
        request = nil
        plannedFor = nil
        pendingRun = false
        waitingForInput = false
        previous = nil
        comparing = false
        overrides = [:]
        set(\.phase, .waiting)
        return argument.isEmpty ? keyword.keyword : keyword.keyword + " " + argument
    }

    // MARK: - Running

    /// Re-plans for the editor's text, or the selection when it is empty.
    /// `runWhenPlanned` runs even a Return-only plan at once (⇥ and ⌘R on a shown result).
    func update(text: String, selection: String?, language: AppLanguage, runWhenPlanned: Bool = false) {
        guard let keyword, let plugin else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if plugin.id == AskTranslatePlugin.id, let previousRequest = request,
           previousRequest.origin == .argument, previousRequest.text != trimmed {
            for key in ["useCloud", "retryService", "skipService", "regenerateService", AskTranslatePlugin.generationOption] {
                overrides.removeValue(forKey: key)
            }
        }
        if plugin is AskAppleProductivitySearchPlugin, let previousRequest = request, previousRequest.text != trimmed {
            overrides.removeValue(forKey: AskAppleProductivitySearchPlugin.readOption)
            overrides.removeValue(forKey: AskAppleProductivitySearchPlugin.openOption)
            overrides.removeValue(forKey: AskAppleProductivitySearchPlugin.accessOption)
        }
        if plugin is AskAppleProductivityPlugin, let previousRequest = request, previousRequest.text != text {
            overrides.removeValue(forKey: AskAppleProductivityPlugin.confirmationOption)
        }
        guard !waitingForInput || !trimmed.isEmpty || runWhenPlanned else { return }
        waitingForInput = false
        let selected = plugin.usesSelectionInput && selection?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? selection?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let options = keyword.options.merging(overrides) { $1 }
        var next: AskPluginRequest?
        if !trimmed.isEmpty {
            let argument = plugin.preservesInputWhitespace ? text : trimmed
            next = AskPluginRequest(text: argument, origin: .argument, keyword: keyword, options: options,
                                    interfaceLanguage: language, selection: selected)
        } else if let selected {
            next = AskPluginRequest(text: selected, origin: .selection, keyword: keyword, options: options,
                                    interfaceLanguage: language, selection: selected)
        } else if plugin.runsWithoutInput {
            next = AskPluginRequest(text: "", origin: .argument, keyword: keyword, options: options,
                                    interfaceLanguage: language)
        } else {
            next = nil
        }
        next?.chain = chain(for: trimmed)
        guard next != request else { return }
        pendingRun = false
        request = next
        if let output { set(\.previous, output) }
        cancel()
        guard let next else { set(\.phase, .waiting); set(\.previous, nil); pendingRun = false; return }
        generation += 1
        let current = generation
        let trace: SemanticSearchTrace? = AskFileSearchPlugin.showsFileResults(for: plugin.id)
            ? (SemanticSearchTrace.current ?? .init()) : nil
        trace?.mark("file-input-accepted")
        task = Task { [weak self] in
            let plan = await plugin.plan(next)
            guard let self, !Task.isCancelled, current == self.generation else { return }
            self.plannedFor = next
            let runNow = (runWhenPlanned || self.pendingRun) && plugin.id != AskTerminalCommandPlugin.id
            self.pendingRun = false
            if plan.mode == .live || runNow {
                self.set(\.phase, .running(plan))
                if plan.mode == .live, !runNow {
                    try? await Task.sleep(for: plan.debounce ?? self.debounce)
                    guard !Task.isCancelled, current == self.generation else { return }
                }
                await SemanticSearchTrace.$current.withValue(trace) {
                    await self.execute(plan, request: next, generation: current, plugin: plugin, submitted: runNow)
                }
            } else {
                self.set(\.phase, .ready(plan))
            }
        }
    }

    /// Return: runs a ready or failed request. False when there is nothing to run.
    @discardableResult
    func run() -> Bool {
        guard let request, let plugin, plugin.id != AskTerminalCommandPlugin.id else { return false }
        if plugin.id == AskTranslatePlugin.id, !AskTranslatePlugin.opensWordBook(request.options), !isPlanCurrent {
            pendingRun = true
            return true
        }
        let plan: AskPluginPlan
        switch phase {
        case let .ready(ready): plan = ready
        case let .failed(failed, failure) where failure.retry: plan = failed
        case let .done(preview, output) where output.translation?.submitted == false: plan = preview
        case let .running(preview) where plugin.id == AskTranslatePlugin.id && preview.values["submitted"] != "true"
            && preview.mode == .live && !AskTranslatePlugin.opensWordBook(request.options): plan = preview
        default: return false
        }
        // The shown plan is for older text: run as soon as the current one is made.
        guard isPlanCurrent else { pendingRun = true; return true }
        cancel()
        generation += 1
        let current = generation
        set(\.phase, .running(plan))
        task = Task { [weak self] in
            await self?.execute(plan, request: request, generation: current, plugin: plugin, submitted: true)
        }
        return true
    }

    /// Runs again with options added: another target language (⇥), another engine (⌘R).
    /// A request waiting for Return keeps waiting; one that ran runs again.
    func rerun(with options: [String: String], selection: String?, text: String, language: AppLanguage) {
        if plugin is AskAppleProductivitySearchPlugin, options[AskAppleProductivitySearchPlugin.accessOption] == nil {
            overrides.removeValue(forKey: AskAppleProductivitySearchPlugin.accessOption)
        }
        var ranBefore: Bool
        switch phase {
        case .running, .done, .failed: ranBefore = true
        case .waiting, .ready: ranBefore = false
        }
        if plugin?.id == AskTranslatePlugin.id, !AskTranslatePlugin.opensWordBook(request?.options ?? [:]) {
            ranBefore = (isPlanCurrent && plan?.values["submitted"] == "true") || options["regenerateService"] != nil
            for key in ["useCloud", "retryService", "skipService", "regenerateService", AskTranslatePlugin.generationOption] {
                overrides.removeValue(forKey: key)
            }
        }
        overrides.merge(options) { $1 }
        request = nil
        update(text: text, selection: selection, language: language, runWhenPlanned: ranBefore)
    }

    /// An index or search setting changed without an edit. Keep live refreshes
    /// debounced so publishing a growing index cannot flood the search worker.
    func refreshLiveResults(text: String, selection: String?, language: AppLanguage) {
        guard plan?.mode == .live else { return }
        request = nil
        update(text: text, selection: selection, language: language)
    }

    /// ⇥ / ⇧⇥: the plugin's next option, applied.
    func cycle(_ step: Int, selection: String?, text: String, language: AppLanguage) -> Bool {
        guard let plugin, let request, let plan else { return false }
        guard let options = plugin.nextOptions(after: plan, request: request, step: step) else { return false }
        rerun(with: options, selection: selection, text: text, language: language)
        return true
    }

    var plan: AskPluginPlan? {
        switch phase {
        case .waiting: nil
        case let .ready(plan), let .running(plan), let .done(plan, _), let .failed(plan, _): plan
        }
    }

    /// The shown plan was made for the text as it is now, so its actions apply to it.
    var isPlanCurrent: Bool { plannedFor != nil && plannedFor == request }

    /// Esc while running: back to ready. False when nothing was running.
    func cancelRun() -> Bool {
        pendingRun = false
        guard case let .running(plan) = phase else { return false }
        cancel()
        generation += 1
        set(\.phase, .ready(plan))
        return true
    }

    private func execute(_ original: AskPluginPlan, request: AskPluginRequest, generation current: Int,
                         plugin: any AskLauncherPlugin, shown: AskPluginOutput? = nil, submitted: Bool = false) async {
        var plan = original
        if plugin.id == AskTranslatePlugin.id, !AskTranslatePlugin.opensWordBook(request.options),
           submitted || original.mode == .onSubmit {
            plan.values["submitted"] = "true"
            set(\.phase, .running(plan))
        }
        guard !Task.isCancelled else { return }
        let metadata = analyticsProperties(for: request.keyword).merging([
            "execution_kind": shown != nil ? "refresh" : (!request.chain.isEmpty ? "workflow_chain" : (submitted || original.mode == .onSubmit ? "submitted" : "live"))
        ]) { _, new in new }
        let explicitRun = shown == nil && (submitted || original.mode == .onSubmit)
        if explicitRun {
            recordedLiveUse = true
            analytics.event(.keyword, "executed", properties: metadata)
            analytics.event(.launcher, "action_executed", properties: metadata.merging(["result_type": "keyword"]) { _, new in new })
        }
        let feature: FeatureUsageAnalytics.Feature? = plugin is AskWorkflowPlugin ? .workflow
            : (plugin.id == AskTranslatePlugin.id && !AskTranslatePlugin.opensWordBook(request.options) && explicitRun ? .translation : nil)
        let run = feature.map { analytics.start($0, properties: metadata) }
        if let run { analyticsRuns[current] = run }
        defer {
            run?.finish(.cancelled)
            analyticsRuns.removeValue(forKey: current)
        }
        do {
            if !Task.isCancelled, current == generation, request.origin == .argument, request.chain.isEmpty {
                onRunInput?(request.keyword, request.text, plugin.title(for: request.keyword))
            }
            var output = try await plugin.run(request, plan: plan) { [weak self] incoming in
                guard let self else { return }
                if let sink = self.handoffSinks[current] { sink(.progress(incoming)); return }
                guard current == self.generation, self.isRunning else { return }
                var partial = incoming
                if let shown = self.partial ?? self.previous,
                   incoming.translation != nil || AskFileSearchPlugin.showsFileResults(for: plugin.id),
                   shown.original == incoming.original {
                    partial.selectedItem = Self.selection(keeping: shown, in: incoming)
                }
                // Streaming snapshots precede an in-flight user star; preserve its confirmed state.
                if let shown = self.partial, let key = partial.wordBook?.key,
                   shown.wordBook?.key == key, let starred = shown.starred {
                    partial = partial.starring(starred)
                }
                if AskFileSearchPlugin.showsFileResults(for: plugin.id) {
                    self.launcherIconCache?.prefetchFiles(partial.items.compactMap(\.fileHit))
                }
                self.set(\.partial, partial)
                SemanticSearchTrace.current?.mark("file-partial-published")
            }
            if let run { output.followUp?.analyticsFlowID = run.id }
            if !Task.isCancelled { run?.finish(output.analyticsOutcome, properties: output.analyticsResultProperties) }
            if let sink = handoffSinks.removeValue(forKey: current) {
                sink(Task.isCancelled ? .cancelled : .done(output))
                return
            }
            guard !Task.isCancelled, current == generation else { return }
            if let shown {
                // A timed rerun keeps the chosen row, and its actions already ran for the first result.
                output.followUp = shown.followUp
                output.selectedItem = Self.selection(keeping: shown, in: output)
            } else if let partial, output.translation != nil || AskFileSearchPlugin.showsFileResults(for: plugin.id) {
                output.selectedItem = Self.selection(keeping: partial, in: output)
            } else if !output.items.isEmpty, output.selected == nil {
                output.selectedItem = output.selectableIndices.first ?? -1
            }
            if let partial, let key = output.wordBook?.key,
               partial.wordBook?.key == key, let starred = partial.starred {
                output = output.starring(starred)
            }
            set(\.previous, nil)
            adopt(output.variables)
            if AskFileSearchPlugin.showsFileResults(for: plugin.id) {
                launcherIconCache?.prefetchFiles(output.items.compactMap(\.fileHit))
            }
            set(\.phase, .done(plan, output))
            shownAt = clock()
            if output.recordsAtOnce, let lookup = output.wordBook { recordWordBook?(lookup) }
            if savesNoteWhenDone {
                set(\.savesNoteWhenDone, false)
                saveNoteWhenDone?(output)
            }
            scheduleRerun(of: output, plan: plan, generation: current, plugin: plugin)
        } catch is CancellationError {
            handoffSinks.removeValue(forKey: current)?(.cancelled)
            return
        } catch {
            run?.finish(Task.isCancelled ? .cancelled : .failed, properties: ["error_kind": "execution_failed"])
            if let sink = handoffSinks.removeValue(forKey: current) {
                sink(.failed(error as? AskPluginFailure ?? AskPluginFailure(message: error.localizedDescription)))
                return
            }
            guard !Task.isCancelled, current == generation else { return }
            var failure = AskPluginFailure.presenting(error)
            failure.followUp?.analyticsFlowID = run?.id
            set(\.previous, nil)
            set(\.phase, .failed(plan, failure))
        }
    }

    // MARK: - Lists

    /// Moves the chosen row of a list by `delta`. False at either end, or without a
    /// list, so the arrows can move on to "Ask AI".
    func moveSelection(_ delta: Int) -> Bool {
        guard delta != 0 else { return false }
        if AskFileSearchPlugin.showsFileResults(for: keyword?.pluginID), isRunning, let partial {
            let indices = partial.selectableIndices
            let position = indices.firstIndex(of: partial.selectedItem) ?? (delta > 0 ? -1 : indices.count)
            let next = position + delta
            return indices.indices.contains(next) && selectItem(indices[next])
        }
        if let output = currentOutput, let translation = output.translation {
            return selectTranslation(output.selectedItem + delta, count: translation.results.count)
        }
        guard case let .done(plan, output) = phase, !output.items.isEmpty else { return false }
        let indices = output.selectableIndices
        let position = indices.firstIndex(of: output.selectedItem) ?? (delta > 0 ? -1 : indices.count)
        let nextPosition = position + delta
        guard indices.indices.contains(nextPosition) else { return false }
        let next = indices[nextPosition]
        var moved = output
        moved.selectedItem = next
        set(\.phase, .done(plan, moved))
        return true
    }

    /// Chooses a row (a click, or the arrows coming back from "Ask AI").
    @discardableResult
    func selectItem(_ index: Int) -> Bool {
        if AskFileSearchPlugin.showsFileResults(for: keyword?.pluginID), isRunning, var partial {
            guard partial.items.indices.contains(index), partial.items[index].valid else { return false }
            partial.selectedItem = index; set(\.partial, partial); return true
        }
        if let output = currentOutput, let translation = output.translation { return selectTranslation(index, count: translation.results.count) }
        guard case let .done(plan, output) = phase, !output.items.isEmpty else { return false }
        let index = min(max(0, index), output.items.count - 1)
        guard output.items[index].valid else { return false }
        var chosen = output
        chosen.selectedItem = index
        set(\.phase, .done(plan, chosen))
        return true
    }

    private func selectTranslation(_ index: Int, count: Int) -> Bool {
        if isRunning, var partial, index >= 0, index < count {
            partial.selectedItem = index
            set(\.partial, partial)
            return true
        }
        guard case let .done(plan, output) = phase, index >= 0, index < count else { return false }
        var selected = output
        selected.selectedItem = index
        set(\.phase, .done(plan, selected))
        return true
    }

    /// The row that was chosen before, found by its id in the new list; else the same place.
    static func selection(keeping shown: AskPluginOutput, in output: AskPluginOutput) -> Int {
        if let stack = output.translation, !stack.results.isEmpty {
            let shownID = shown.translation.flatMap { stack in
                stack.results.indices.contains(shown.selectedItem) ? stack.results[shown.selectedItem].id : nil
            }
            return stack.results.firstIndex(where: { $0.id == shownID }) ?? 0
        }
        guard !output.items.isEmpty else { return 0 }
        if let id = shown.selected?.id,
           let index = output.items.firstIndex(where: { $0.valid && $0.id == id }) { return index }
        return output.selectableIndices.first(where: { $0 >= shown.selectedItem })
            ?? output.selectableIndices.last ?? -1
    }

    /// A workflow's `variables` become options for every later run in this keyword
    /// mode. The current request takes them too, so it still counts as the one shown.
    private func adopt(_ variables: [String: String]) {
        guard !variables.isEmpty else { return }
        overrides.merge(variables) { $1 }
        request?.options.merge(variables) { $1 }
        plannedFor?.options.merge(variables) { $1 }
    }

    /// A list that asks to run again (`rerun`) does, quietly, while it is shown.
    /// Anything that changes the request or leaves keyword mode cancels it.
    private func scheduleRerun(of output: AskPluginOutput, plan: AskPluginPlan, generation current: Int,
                               plugin: any AskLauncherPlugin) {
        guard let seconds = output.rerunAfter else { return }
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(AskWorkflowItemList.minimumRerun, seconds)))
            guard let self, !Task.isCancelled, current == self.generation, let request = self.request,
                  case let .done(_, shown) = self.phase else { return }
            await self.execute(plan, request: request, generation: current, plugin: plugin, shown: shown)
        }
    }

    private func cancel() {
        analyticsRuns[generation]?.finish(.cancelled)
        task?.cancel()
        task = nil
        shownAt = nil
        set(\.partial, nil)
        set(\.savesNoteWhenDone, false)
    }

    private func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<AskPluginSession, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }
}

// MARK: - Word book

extension AskPluginSession {
    /// The shown result was used (copied, read aloud, starred…) or stayed long enough:
    /// the word it looked up goes into the word book.
    func settleWordBook() {
        guard let lookup = currentOutput?.wordBook else { return }
        recordWordBook?(lookup)
    }

    /// Shows the word as starred or not without running again: the result, or its row in a list.
    func showStarred(_ starred: Bool, key: String) {
        if let partial, partial.wordBook?.key == key {
            set(\.partial, partial.starring(starred))
            return
        }
        guard case let .done(plan, output) = phase else { return }
        if output.wordBook?.key == key {
            set(\.phase, .done(plan, output.starring(starred)))
        } else if let index = output.items.firstIndex(where: { $0.id == key }) {
            var listed = output
            listed.items[index] = output.items[index].starring(starred)
            set(\.phase, .done(plan, listed))
        }
    }
}

// MARK: - runKeyword

extension AskPluginSession {
    /// A workflow's `runKeyword`: enters `found` with `text` after it and runs it at
    /// once, remembering `chain` (the keywords so far) for the run's own actions.
    func chain(to found: AskKeyword, text: String, chain: [String], selection: String?, language: AppLanguage) {
        guard plugin(for: found) != nil else { return }
        deactivate()
        set(\.hint, nil)
        activate(found)
        chained = (chain, text.trimmingCharacters(in: .whitespacesAndNewlines))
        update(text: text, selection: selection, language: language, runWhenPlanned: true)
    }

    /// The chain a request for `text` carries: the one `runKeyword` started while the
    /// text is still what it put in; typing something else starts a chain of its own.
    private func chain(for text: String) -> [String] {
        if chained?.text != text {
            chained = nil
        }
        return chained?.keywords ?? []
    }
}

// MARK: - Result windows and notes

/// A result leaving the launcher for a window of its own (⌘O), with what it needs to run again.
struct AskPluginHandoff {
    enum Event {
        case progress(AskPluginOutput)
        case done(AskPluginOutput)
        case failed(AskPluginFailure)
        case cancelled
    }

    typealias Sink = @MainActor (Event) -> Void

    var plugin: any AskLauncherPlugin
    var plan: AskPluginPlan
    var request: AskPluginRequest
    /// The result so far: finished, or as much as has streamed in.
    var output: AskPluginOutput?
    /// Still streaming: the rest arrives through the sink.
    var running: Bool
    /// Stops a run that is still going; does nothing once it ended.
    var cancel: @MainActor () -> Void
}

extension AskPluginSession {
    /// The shown result, or the one streaming in.
    var currentOutput: AskPluginOutput? { output ?? (isRunning ? partial : nil) }

    /// A finished result or a submitted run can move without starting another request.
    var canHandOff: Bool {
        guard plugin != nil, request != nil, isPlanCurrent else { return false }
        switch phase {
        case .done: return true
        case let .running(plan): return (plan.mode == .onSubmit || canHandOffTranslationPreview) && task != nil
        default: return false
        }
    }

    private var canHandOffTranslationPreview: Bool {
        plugin?.id == AskTranslatePlugin.id && request?.text.isEmpty == false
            && !AskTranslatePlugin.opensWordBook(request?.options ?? [:])
    }

    /// Hands the shown result to `sink`'s owner. A run still streaming keeps going and
    /// reports there from now on; the launcher can close without stopping it. Nil
    /// when there is no result to hand over.
    func handOff(to sink: @escaping AskPluginHandoff.Sink) -> AskPluginHandoff? {
        guard canHandOff, let plugin, let request else { return nil }
        switch phase {
        case let .done(plan, output):
            return AskPluginHandoff(plugin: plugin, plan: plan, request: request, output: output, running: false,
                                    cancel: {})
        case let .running(plan):
            // A live plan may still be waiting out its debounce, with nothing yet to hand over.
            guard plan.mode == .onSubmit || canHandOffTranslationPreview, let running = task else { return nil }
            // Leaving the running phase clears `partial`, so take it first.
            let streamed = partial
            let handed = generation
            handoffSinks[handed] = sink
            // The run no longer belongs to the launcher: closing it must not cancel the run.
            task = nil
            generation += 1
            set(\.savesNoteWhenDone, false)
            set(\.phase, .ready(plan))
            return AskPluginHandoff(plugin: plugin, plan: plan, request: request, output: streamed, running: true,
                                    cancel: { running.cancel() })
        default:
            return nil
        }
    }

    /// ⌘S while streaming: asks to save the result once it is done, or takes the request back.
    func toggleSaveNoteWhenDone() {
        guard isRunning else { return }
        set(\.savesNoteWhenDone, !savesNoteWhenDone)
    }

    /// Shows the result as saved in the notes or not, without running again.
    func showNoteSaved(_ saved: Bool) {
        guard case let .done(plan, output) = phase, output.starred != nil else { return }
        set(\.phase, .done(plan, output.noteSaving(saved)))
    }
}

extension AskPluginSession {
    func analyticsProperties(for keyword: AskKeyword) -> [String: String] {
        var values = ["entry_point": "launcher", "plugin_id": "custom", "keyword_kind": "custom"]
        if AskPluginRegistry.pluginIDs.contains(keyword.pluginID) {
            values["plugin_id"] = keyword.pluginID
            if let builtIn = AskPluginRegistry.defaultKeywords.first(where: {
                $0.pluginID == keyword.pluginID && $0.contains(keyword.keyword) && $0.options == keyword.options
            }) {
                values["keyword_id"] = builtIn.id
                values["keyword_kind"] = "builtin"
            }
        }
        if let workflow = plugin(for: keyword) as? AskWorkflowPlugin {
            values["plugin_id"] = "workflow"
            values["keyword_kind"] = "workflow"
            values["workflow_source"] = "custom"
            values["runtime"] = workflow.manifest?.command.runtime.rawValue ?? "unknown"
            if let id = workflow.manifest?.origin?.gallery,
               Self.analyticsGalleryIDs.contains(id) {
                values["workflow_source"] = "gallery"
                values["workflow_id"] = id
            }
        }
        return values
    }

    private static let analyticsGalleryIDs = Set(AskWorkflowGallery.bundled.items.map(\.id))

    func recordResultUse() {
        guard !recordedLiveUse, let keyword,
              currentOutput != nil || (isPlanCurrent && plan?.actions.isEmpty == false) else { return }
        recordedLiveUse = true
        var properties = analyticsProperties(for: keyword)
        properties["execution_kind"] = "result_action"
        analytics.event(.keyword, "executed", properties: properties)
    }
}
