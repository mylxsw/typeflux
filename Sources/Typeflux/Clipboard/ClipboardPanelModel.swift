import Combine
import Foundation

/// State and keyboard behavior of the clipboard panel. Holds no AppKit objects, so the
/// panel's logic is tested without a window; actions are forwarded to `onAction`.
final class ClipboardPanelModel: ObservableObject {
    /// One list row: the entry, its position among the visible entries and, on the first row of
    /// a section, the section header. Built once per filter change, never while rendering.
    struct Row: Identifiable, Equatable {
        let entry: ClipboardEntry
        let index: Int
        let header: ClipboardFeed.Section?

        var id: String { entry.id }
    }

    @Published private(set) var entries: [ClipboardEntry] = []
    @Published private(set) var visibleEntries: [ClipboardEntry] = []
    @Published private(set) var rows: [Row] = []
    @Published private(set) var category: ClipboardCategory = .all

    @Published var query = "" {
        didSet { if !isResetting, query != oldValue { refilter(resetSelection: true) } }
    }

    @Published var selectedIndex = 0 {
        didSet { if selectedIndex != oldValue { schedulePreview() } }
    }

    @Published private(set) var notice: String?
    @Published private(set) var noticeOffersServices = false
    /// Only entries copied from this app are shown.
    @Published private(set) var appFilter: ClipboardAppFilter?
    /// A permanent snippet edit, kept open when validation or persistence fails.
    @Published var snippetDraft: ClipboardSnippetDraft?
    @Published var snippetError: String?
    var onSaveSnippet: ((ClipboardSnippetDraft) throws -> ClipboardItem)?
    /// Text being edited before pasting (`⌘E`); `nil` when not editing.
    @Published var editingText: String?
    @Published private(set) var pendingConfirmation: ClipboardPanelConfirmation?
    /// Mirrors the recording pause, shown in the footer.
    @Published var isRecordingPaused = false
    /// Whether the side preview pane is shown.
    @Published var showsPreview = false {
        didSet {
            guard showsPreview != oldValue else { return }
            previewEntry = showsPreview ? selectedEntry : nil
            onPreviewVisibilityChange?(showsPreview)
        }
    }

    /// The entry the preview pane shows. Trails the selection by `previewDelay`, so holding an
    /// arrow key moves the highlight without decoding a large preview for every row passed.
    @Published private(set) var previewEntry: ClipboardEntry?
    /// Index of the first row fully inside the list's viewport; `⌘5` pastes it.
    @Published private(set) var firstVisibleIndex = 0
    /// Bumped when the list should scroll back to its first row, e.g. after a new search.
    @Published private(set) var scrollToTopRequest = 0

    /// Images picked for stitching, by entry ID, in the order they were picked.
    @Published var stitchSelection: [String] = []
    /// Entry that starts a ⇧-click range in the stitch pick.
    var stitchAnchorID: String?
    /// The pick before the current ⇧ range or ⇧-drag began; another range replaces it.
    var stitchRangeBase: [String]?
    var onAction: ((ClipboardEntryAction, ClipboardEntry) -> Void)?
    /// Opens these images in the stitch panel, in order.
    var onStitch: (([URL]) -> Void)?
    var onCommand: ((ClipboardPanelCommand) -> Void)?
    var onDismiss: (() -> Void)?
    var onPanelStyleChange: ((ClipboardPanelStyle) -> Void)?
    var onPreviewVisibilityChange: ((Bool) -> Void)?
    var fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    var now: () -> Date = Date.init
    var previewDelay: TimeInterval = 0.12
    /// A single click pastes the row instead of selecting it.
    var singleClickPastes = false

    private var noticeGeneration = 0
    private var previewWorkItem: DispatchWorkItem?
    /// Whether an entry's files are gone, checked once per entry per session instead of on every redraw.
    private var missingCache: [String: Bool] = [:]
    /// Lowercase-insensitive search text per entry ID, built once per entry list.
    private var searchIndex: [String: String]?
    private var isResetting = false

    var isSearching: Bool {
        !ClipboardFeed.searchTerm(for: query).isEmpty
    }

    var selectedEntry: ClipboardEntry? {
        visibleEntries.indices.contains(selectedIndex) ? visibleEntries[selectedIndex] : nil
    }

    /// Starts a new session: all entries, no search, first row selected — or, with
    /// `selectFirstUnpinned`, the newest row below the pinned ones.
    func reset(entries: [ClipboardEntry], selectFirstUnpinned: Bool = false) {
        isResetting = true
        missingCache = [:]
        setEntries(entries)
        notice = nil
        noticeOffersServices = false
        noticeGeneration += 1
        editingText = nil
        snippetDraft = nil
        snippetError = nil
        pendingConfirmation = nil
        stitchSelection = []
        stitchAnchorID = nil
        stitchRangeBase = nil
        appFilter = nil
        query = ""
        category = ClipboardFeed.initialCategory(for: entries)
        isResetting = false
        refilter(resetSelection: true)
        if selectFirstUnpinned, let index = visibleEntries.firstIndex(where: { !$0.isPinned }) {
            selectedIndex = index
            refreshPreviewNow()
        }
    }

    /// Called on mouse release; selection on press remains independent of paste actions.
    func click(index: Int, clickCount: Int = 1) {
        guard clickCount == 1 || (clickCount == 2 && !singleClickPastes) else { return }
        if singleClickPastes || clickCount == 2 {
            perform(.paste, at: index)
        } else {
            select(index: index)
        }
    }

    /// Replaces the entries after an edit, keeping the selection on the same row when it still exists.
    func replaceEntries(_ entries: [ClipboardEntry]) {
        guard entries != self.entries else {
            refreshMissingContent()
            return
        }
        let selectedID = selectedEntry?.id
        let previousIndex = selectedIndex
        missingCache = [:]
        setEntries(entries)
        refilter(resetSelection: false)
        if let selectedID, let index = visibleEntries.firstIndex(where: { $0.id == selectedID }) {
            selectedIndex = index
        } else {
            selectedIndex = clampedIndex(previousIndex)
        }
        refreshPreviewNow()
    }

    func moveSelection(by delta: Int) {
        selectedIndex = clampedIndex(selectedIndex + delta)
    }

    func select(index: Int) {
        guard visibleEntries.indices.contains(index) else { return }
        selectedIndex = index
        stitchRangeBase = nil
        stitchAnchorID = canStitch(at: index) ? visibleEntries[index].id : nil
    }

    /// Category shortcuts leave the browsing tab and current selection in place while searching.
    func selectCategory(_ category: ClipboardCategory) {
        guard !isSearching, category != self.category else { return }
        self.category = category
        if category != .all { appFilter = nil }
        refilter(resetSelection: true)
    }

    func cycleCategory(forward: Bool) {
        let all = ClipboardCategory.allCases
        let current = all.firstIndex(of: category) ?? 0
        selectCategory(all[(current + (forward ? 1 : all.count - 1)) % all.count])
    }

    func togglePreview() {
        showsPreview.toggle()
    }

    func section(for entry: ClipboardEntry) -> ClipboardFeed.Section {
        ClipboardFeed.section(for: entry, now: now())
    }

    /// True when the files behind an entry were moved or deleted since they were copied. Checks the
    /// disk every time; actions use it so they never act on a file that just disappeared.
    func isMissing(_ entry: ClipboardEntry) -> Bool {
        entry.hasMissingContent(fileExists: fileExists)
    }

    /// `isMissing` remembered for the session; rows and menus use it while rendering.
    func isMarkedMissing(_ entry: ClipboardEntry) -> Bool {
        guard entry.imagePath != nil || !entry.filePaths.isEmpty else { return false }
        if let cached = missingCache[entry.id] { return cached }
        let missing = isMissing(entry)
        missingCache[entry.id] = missing
        return missing
    }

    func refreshMissingContent() {
        let checked = entries.filter { missingCache[$0.id] != nil }
        var changed = false
        for entry in checked {
            let missing = isMissing(entry)
            if missingCache.updateValue(missing, forKey: entry.id) != missing { changed = true }
        }
        if changed { objectWillChange.send() }
    }

    func showContentFailure(_ failure: ClipboardContentAction.Failure) {
        if failure == .missingFile { refreshMissingContent() }
        showNotice(failure.message, offersServices: failure == .previewPaused)
    }

    func actions(for entry: ClipboardEntry) -> [ClipboardEntryAction] {
        ClipboardEntryAction.available(for: entry)
    }

    func isEnabled(_ action: ClipboardEntryAction, for entry: ClipboardEntry) -> Bool {
        !(action.requiresContent && isMarkedMissing(entry))
    }

    /// Runs an action on the entry at `index`, or on the selected entry. Panel-side actions
    /// (editing, filtering by app, deleting an app's items) are handled here.
    func perform(_ action: ClipboardEntryAction, at index: Int? = nil) {
        if let index { select(index: index) }
        guard let selected = selectedEntry else { return }
        // ⌘E edits text before pasting, and opens images in the editor.
        let action = action == .editBeforePaste && !selected.imageURLs.isEmpty ? .editImage : action
        // A pick goes to the stitch panel as a whole; without one, the selected entry stitches like any action.
        if action == .stitchImages, !stitchSelection.isEmpty, stitchPicked(fallback: nil) { return }
        guard let entry = selectedEntry, actions(for: entry).contains(action) else { return }
        switch action {
        case .saveSnippet, .editSnippet:
            snippetDraft = ClipboardSnippetDraft(entry: entry)
            snippetError = nil
            return
        case .delete where entry.snippet != nil:
            pendingConfirmation = .deleteSnippet(entry)
            return
        case .editBeforePaste:
            editingText = entry.text
            return
        case .showOnlyApp:
            setAppFilter(ClipboardAppFilter(entry: entry))
            return
        case .deleteAllFromApp:
            if let app = ClipboardAppFilter(entry: entry) {
                let count = entries.filter { $0.sourceBundleID == app.bundleID && !$0.isPinned && $0.snippet == nil }.count
                pendingConfirmation = .deleteApp(app, count: count)
            }
            return
        default:
            break
        }
        if action.requiresContent {
            let missing = isMissing(entry)
            missingCache[entry.id] = missing
            if missing {
                showContentFailure(.missingFile)
                return
            }
        }
        onAction?(action, entry)
    }

    // MARK: - Number shortcuts

    /// Row shortcuts follow the category shortcuts and start at the first fully visible row.
    func shortcutNumber(at index: Int) -> Int? {
        guard visibleEntries.indices.contains(index), index >= firstVisibleIndex else { return nil }
        return AskLauncherNumberShortcuts.number(at: ClipboardCategory.allCases.count + (index - firstVisibleIndex))
    }

    /// `⌘5`…`⌘9` paste the first through fifth rows starting at the viewport's first visible row.
    func quickPaste(number: Int) {
        let categoryCount = ClipboardCategory.allCases.count
        guard (1 ... 9).contains(number), number > categoryCount else { return }
        let index = firstVisibleIndex + (number - categoryCount - 1)
        guard visibleEntries.indices.contains(index) else { return }
        perform(.paste, at: index)
    }

    /// Records which row the list shows first; the view reports it as the list scrolls.
    func updateFirstVisibleIndex(_ index: Int) {
        let clamped = max(0, min(index, max(0, visibleEntries.count - 1)))
        if clamped != firstVisibleIndex { firstVisibleIndex = clamped }
    }

    /// The first row whose frame lies fully inside a viewport `height` points tall, given row
    /// frames in the viewport's coordinates. Rows partly scrolled out do not count; when no row
    /// fits completely (a very tall row), the first row reaching into the viewport is used.
    static func firstFullyVisibleIndex(frames: [Int: ClosedRange<CGFloat>], viewportHeight: CGFloat) -> Int? {
        let tolerance: CGFloat = 1
        let ordered = frames.sorted { $0.key < $1.key }
        if let full = ordered.first(where: {
            $0.value.lowerBound >= -tolerance && $0.value.upperBound <= viewportHeight + tolerance
        }) {
            return full.key
        }
        return ordered.first { $0.value.upperBound > 0 && $0.value.lowerBound < viewportHeight }?.key
    }

    func showNotice(_ message: String, offersServices: Bool = false) {
        notice = message
        noticeOffersServices = offersServices
        noticeGeneration += 1
        guard !offersServices else { return }
        let generation = noticeGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            guard let self, noticeGeneration == generation else { return }
            notice = nil
        }
    }

    // MARK: - Private

    private func setEntries(_ entries: [ClipboardEntry]) {
        self.entries = entries
        searchIndex = nil
    }

    private func refilter(resetSelection: Bool) {
        let signpost = ClipboardPerformance.begin("refilter")
        defer { ClipboardPerformance.end("refilter", signpost) }
        if isSearching, searchIndex == nil {
            searchIndex = Dictionary(
                entries.map { ($0.id, ClipboardFeed.searchableText(of: $0)) },
                uniquingKeysWith: { first, _ in first }
            )
        }
        let searchIndex = searchIndex
        visibleEntries = ClipboardFeed.filter(
            entries, category: category, query: query, sourceBundleID: appFilter?.bundleID, searchesAllCategories: true
        ) { [searchIndex] entry in
            searchIndex?[entry.id] ?? ClipboardFeed.searchableText(of: entry)
        }
        rows = Self.rows(for: visibleEntries, now: now())
        stitchRangeBase = nil
        if let anchor = stitchAnchorID, !visibleEntries.contains(where: { $0.id == anchor }) {
            stitchAnchorID = nil
        }
        if resetSelection {
            firstVisibleIndex = 0
            scrollToTopRequest += 1
        } else {
            firstVisibleIndex = min(firstVisibleIndex, max(0, visibleEntries.count - 1))
        }
        selectedIndex = resetSelection ? 0 : clampedIndex(selectedIndex)
        refreshPreviewNow()
    }

    static func rows(for entries: [ClipboardEntry], now: Date) -> [Row] {
        var previous: ClipboardFeed.Section?
        return entries.enumerated().map { index, entry in
            let section = ClipboardFeed.section(for: entry, now: now)
            defer { previous = section }
            return Row(entry: entry, index: index, header: section == previous ? nil : section)
        }
    }

    private func schedulePreview() {
        previewWorkItem?.cancel()
        guard showsPreview else { return }
        guard previewDelay > 0 else {
            refreshPreviewNow()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.refreshPreviewNow() }
        previewWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + previewDelay, execute: work)
    }

    private func refreshPreviewNow() {
        previewWorkItem?.cancel()
        previewWorkItem = nil
        let next = showsPreview ? selectedEntry : nil
        if next != previewEntry { previewEntry = next }
    }

    private func clampedIndex(_ index: Int) -> Int {
        max(0, min(index, visibleEntries.count - 1))
    }
}

// MARK: - Panel commands

extension ClipboardPanelModel {
    func setAppFilter(_ filter: ClipboardAppFilter?) {
        guard filter != appFilter else { return }
        appFilter = filter
        refilter(resetSelection: true)
    }

    /// Pastes the edited text and leaves editing; empty text is not pasted.
    func commitEdit() {
        guard let text = editingText else { return }
        editingText = nil
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onCommand?(.pasteText(text))
    }

    func cancelEdit() {
        editingText = nil
    }

    /// Asks to delete every unpinned clipboard item; voice results stay.
    func requestClearUnpinned() {
        let count = entries.filter { !$0.isPinned && $0.snippet == nil && $0.kind != .voice }.count
        guard count > 0 else {
            showNotice(L("clipboard.notice.nothingToClear"))
            return
        }
        pendingConfirmation = .clearUnpinned(count: count)
    }

    func confirmPending() {
        guard let pending = pendingConfirmation else { return }
        pendingConfirmation = nil
        onCommand?(pending.command)
    }

    func cancelPending() {
        pendingConfirmation = nil
    }

    func send(_ command: ClipboardPanelCommand) {
        onCommand?(command)
    }

    /// Escape backs out one step: a confirmation, the editor, the search, the app filter, then
    /// the panel itself.
    func cancel() {
        if pendingConfirmation != nil {
            pendingConfirmation = nil
        } else if snippetDraft != nil {
            cancelSnippetEdit()
        } else if editingText != nil {
            editingText = nil
        } else if !stitchSelection.isEmpty {
            clearStitchSelection()
        } else if !query.isEmpty {
            query = ""
        } else if appFilter != nil {
            setAppFilter(nil)
        } else {
            onDismiss?()
        }
    }
}

// MARK: - Shelf

extension ClipboardPanelModel {
    func moveToFirst() {
        select(index: 0)
    }

    /// An entry dropped into another app was used, as if pasted, so the panel closes.
    func dragEnded(accepted: Bool) {
        if accepted { onDismiss?() }
    }

    func moveToLast() {
        select(index: visibleEntries.count - 1)
    }

    /// Apps behind the clipboard items in panel order (pinned, then newest), for the shelf's
    /// app buttons.
    func recentSourceApps(limit: Int) -> [ClipboardAppFilter] {
        var seen = Set<String>()
        var apps: [ClipboardAppFilter] = []
        for entry in entries where entry.snippet == nil && apps.count < limit {
            guard let app = ClipboardAppFilter(entry: entry), seen.insert(app.bundleID).inserted else { continue }
            apps.append(app)
        }
        return apps
    }
}
