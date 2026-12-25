import CoreGraphics
import Foundation

/// Choosing the images to stitch: copied images, added files and new captures in one list, seen large before they
/// are picked. The pick is a draft: the strip changes only once it is confirmed.
@MainActor
final class ScreenshotStitchPicker: ObservableObject { // swiftlint:disable:this type_body_length
    /// One image in the list. The clipboard entry describes it the way the clipboard panel does.
    struct Candidate: Identifiable, Equatable, Sendable {
        /// The file's path, or a unique name for an image without a file.
        let id: String
        let url: URL?
        let entry: ClipboardEntry
        /// Copied, so it has a copy time; added files and captures have none.
        var isCopied = true
    }

    struct Row: Identifiable, Equatable {
        let candidate: Candidate
        /// The day's title above its first row.
        let header: String?

        var id: String { candidate.id }
    }

    /// Where an image's pixels come from.
    enum Pixels {
        case memory(CGImage)
        case file(URL)
    }

    @Published private(set) var isActive = false
    @Published private(set) var rows: [Row] = []
    /// The picked images in order.
    @Published private(set) var picked: [String] = []
    @Published private(set) var highlighted: String?
    @Published var isQuickLooking = false
    /// The copied images are still being read.
    @Published private(set) var isLoading = false
    /// The strip had images when picking began, so leaving goes back to it.
    private(set) var hasStrip = false

    private let clipboardEntries: @Sendable () -> [ClipboardEntry]
    private var copied: [Candidate] = []
    private var added: [Candidate] = []
    private var images: [String: ScreenshotLoadedImage] = [:]
    private var itemIDs: [String: UUID] = [:]
    private var reloadTask: Task<Void, Never>?
    private var addTask: Task<Void, Never>?
    /// Bumped when picking begins or ends, so a late load is ignored.
    private var session = 0
    private let thumbnails = NSCache<NSString, CGImage>()

    init(clipboardEntries: @escaping @Sendable () -> [ClipboardEntry]) {
        self.clipboardEntries = clipboardEntries
        thumbnails.countLimit = 300
        thumbnails.totalCostLimit = 64 << 20
    }

    var candidates: [Candidate] { rows.map(\.candidate) }
    var current: Candidate? { highlighted.flatMap(candidate(_:)) }
    var isFull: Bool { picked.count >= ScreenshotStitchModel.maxItems }

    // MARK: Session

    /// Starts picking with the strip's images picked in their order.
    func begin(items: [ScreenshotStitchModel.Item]) {
        end()
        isActive = true
        hasStrip = !items.isEmpty
        for item in items {
            var id = item.url.map(Self.id(for:)) ?? "item-\(item.id.uuidString)"
            if itemIDs[id] != nil { id = "item-\(item.id.uuidString)" }
            itemIDs[id] = item.id
            images[id] = ScreenshotLoadedImage(image: item.image, scale: item.scale, url: item.url, type: nil)
            added.append(Self.candidate(id: id, url: item.url, width: item.image.width, height: item.image.height))
            picked.append(id)
        }
        rebuild()
        reload()
    }

    func end() {
        session += 1
        reloadTask?.cancel()
        reloadTask = nil
        addTask?.cancel()
        addTask = nil
        isActive = false
        isLoading = false
        isQuickLooking = false
        hasStrip = false
        copied = []
        added = []
        images = [:]
        itemIDs = [:]
        picked = []
        highlighted = nil
        rows = []
        thumbnails.removeAllObjects()
    }

    /// Reads the copied images again, off the main thread; picks and the highlight stay.
    func reload() {
        guard isActive, reloadTask == nil else { return }
        isLoading = copied.isEmpty
        let read = clipboardEntries, session = session
        reloadTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { Self.candidates(from: read()) }.value
            guard let self, session == self.session else { return }
            self.reloadTask = nil
            self.isLoading = false
            // A picked image whose record was cleared meanwhile stays in the list.
            let ids = Set(found.map(\.id))
            self.added += self.copied.filter { candidate in
                !ids.contains(candidate.id) && self.picked.contains(candidate.id)
                    && !self.added.contains { $0.id == candidate.id }
            }
            self.copied = found
            self.rebuild()
        }
    }

    /// Waits for the loads started so far; for tests.
    func settle() async {
        while let task = reloadTask ?? addTask { await task.value }
    }

    // MARK: Picking

    func order(of id: String) -> Int? { picked.firstIndex(of: id).map { $0 + 1 } }

    func highlight(_ id: String) {
        if highlighted != id, candidate(id) != nil { highlighted = id }
    }

    func moveHighlight(by step: Int) {
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == highlighted } ?? 0
        highlighted = rows[min(max(index + step, 0), rows.count - 1)].id
    }

    /// Picks an image after the last one, or takes it out.
    /// - Returns: false when there is no room for it.
    @discardableResult
    func toggle(_ id: String) -> Bool {
        if let index = picked.firstIndex(of: id) {
            picked.remove(at: index)
            return true
        }
        return pick(id)
    }

    @discardableResult
    private func pick(_ id: String) -> Bool {
        guard !picked.contains(id) else { return true }
        guard candidate(id) != nil, !isFull else { return false }
        picked.append(id)
        return true
    }

    // MARK: Adding

    /// Adds image files to the list and picks them.
    /// - Parameter completion: called with how many could not be read and how many found no room.
    func add(_ urls: [URL], completion: @escaping (_ unreadable: Int, _ overflow: Int) -> Void = { _, _ in }) {
        guard isActive, !urls.isEmpty else { return }
        let session = session, previous = addTask
        addTask = Task { [weak self] in
            await previous?.value
            let found = await Task.detached(priority: .userInitiated) {
                urls.compactMap { url in
                    ScreenshotImageLoader.pixelSize(of: url).map {
                        Self.candidate(id: Self.id(for: url), url: url, width: Int($0.width), height: Int($0.height))
                    }
                }
            }.value
            guard let self, session == self.session else { return }
            self.addTask = nil
            completion(urls.count - found.count, self.include(found))
        }
    }

    /// Adds images already in memory, such as a new capture, and picks them.
    /// - Returns: how many found room.
    @discardableResult
    func add(_ loaded: [ScreenshotLoadedImage]) -> Int {
        guard isActive else { return 0 }
        let found = loaded.map { image -> Candidate in
            let id = image.url.map(Self.id(for:)) ?? "capture-\(UUID().uuidString)"
            images[id] = image
            return Self.candidate(id: id, url: image.url, width: image.image.width, height: image.image.height)
        }
        return found.count - include(found)
    }

    /// - Returns: how many found no room; they are listed but not picked.
    private func include(_ found: [Candidate]) -> Int {
        // Newest first, so the first of a batch is listed above the rest.
        for candidate in found.reversed() where self.candidate(candidate.id) == nil {
            added.insert(candidate, at: 0)
        }
        rebuild()
        let overflow = found.filter { !pick($0.id) }.count
        if let first = found.first { highlighted = first.id }
        return overflow
    }

    // MARK: Result

    /// The picked images in order, for `ScreenshotStitchModel.arrange`.
    func slots() -> [ScreenshotStitchModel.Slot] {
        picked.compactMap { id in
            if let item = itemIDs[id] { return .item(item) }
            if let image = images[id] { return .load { image } }
            guard let url = candidate(id)?.url else { return nil }
            return .load { try? ScreenshotImageLoader.load(url) }
        }
    }

    // MARK: Pixels

    func pixels(of candidate: Candidate) -> Pixels? {
        if let image = images[candidate.id] { return .memory(image.image) }
        return candidate.url.map(Pixels.file)
    }

    func cachedThumbnail(of candidate: Candidate) -> CGImage? {
        thumbnails.object(forKey: candidate.id as NSString)
    }

    /// The list's small copy, whose shortest side fills a row at 2×.
    func thumbnail(of candidate: Candidate) async -> CGImage? {
        if let cached = cachedThumbnail(of: candidate) { return cached }
        guard let pixels = pixels(of: candidate) else { return nil }
        let side = ScreenshotStitchModel.thumbnailSide, session = session
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            switch pixels {
            case let .file(url): return ScreenshotImageLoader.thumbnail(url, filling: side)
            case let .memory(image):
                let longest = ScreenshotImageLoader.longestSide(filling: side, width: image.width, height: image.height)
                return ScreenshotStitchRenderer.thumbnail(of: image, maxDimension: longest).image
            }
        }.value
        if let image, session == self.session {
            thumbnails.setObject(image, forKey: candidate.id as NSString, cost: image.bytesPerRow * image.height)
        }
        return image
    }

    /// The large preview: the image itself, or a copy sharp enough at any size the window shows it.
    nonisolated static func largeImage(_ pixels: Pixels) async -> CGImage? {
        switch pixels {
        case let .memory(image): image
        case let .file(url): await Task.detached(priority: .userInitiated) {
            let size = ScreenshotImageLoader.pixelSize(of: url)
            return ScreenshotImageLoader.thumbnail(url, maxPixelSize: previewSide(for: size))
        }.value
        }
    }

    /// Enough pixels for a wide image across a large window, and for a long one at reading width.
    nonisolated static func previewSide(for size: CGSize?) -> Int {
        guard let size, size.width > 0, size.height > 0 else { return 2400 }
        let atReadingWidth = size.height / size.width * ScreenshotStitchLargeImage.Fit.quickLook.readingWidth * 2
        return Int(min(max(2400, atReadingWidth), ScreenshotStitchLayout.maxDimension, max(size.width, size.height)))
    }

    // MARK: List

    private func candidate(_ id: String) -> Candidate? {
        rows.first { $0.id == id }?.candidate
    }

    private func rebuild() {
        let copiedIDs = Set(copied.map(\.id))
        let all = added.filter { !copiedIDs.contains($0.id) } + copied
        rows = Self.rows(all, now: Date())
        if highlighted.flatMap(candidate(_:)) == nil { highlighted = rows.first?.id }
    }

    /// Groups by day. The input is ordered: added images, then copied ones, newest first.
    static func rows(_ candidates: [Candidate], now: Date, calendar: Calendar = .current) -> [Row] {
        var previous: ClipboardFeed.Section?
        return candidates.map { candidate in
            let section = ClipboardFeed.section(for: candidate.entry.date, now: now, calendar: calendar)
            defer { previous = section }
            return Row(candidate: candidate, header: section == previous ? nil : section.title)
        }
    }

    /// Every still image among the copied entries, newest first, once per file and only where the file exists.
    nonisolated static func candidates(from entries: [ClipboardEntry],
                                       fileManager: FileManager = .default) -> [Candidate] {
        var seen: Set<String> = []
        var result: [Candidate] = []
        for entry in entries.sorted(by: { $0.date > $1.date }) {
            let urls = entry.imageURLs
            for url in urls {
                let id = id(for: url)
                guard !seen.contains(id), fileManager.fileExists(atPath: url.path),
                      let size = (urls.count == 1 ? entry.imagePixelSize : nil)
                      ?? ScreenshotImageLoader.pixelSize(of: url) else { continue }
                seen.insert(id)
                result.append(Candidate(id: id, url: url, entry: ClipboardEntry(
                    origin: entry.origin, kind: .image, date: entry.date, text: nil,
                    filePaths: entry.imagePath == nil ? [url.path] : [], imagePath: entry.imagePath,
                    imagePixelSize: size, byteSize: 0, sourceBundleID: entry.sourceBundleID,
                    sourceAppName: entry.sourceAppName, isPinned: false
                )))
            }
        }
        return result
    }

    nonisolated static func id(for url: URL) -> String { url.standardizedFileURL.path }

    /// An added file, a capture or an image from the strip.
    nonisolated private static func candidate(id: String, url: URL?, width: Int, height: Int) -> Candidate {
        Candidate(id: id, url: url, entry: ClipboardEntry(
            origin: .clipboard(UUID()), kind: .image, date: Date(), text: nil, filePaths: url.map { [$0.path] } ?? [],
            imagePath: nil, imagePixelSize: CGSize(width: width, height: height), byteSize: 0, sourceBundleID: nil,
            sourceAppName: nil, isPinned: false
        ), isCopied: false)
    }

    // MARK: Text

    /// "PNG · 1440×900 · Safari · 14:46"; an added file shows its name instead of an app and a time.
    static func details(of candidate: Candidate, now: Date = Date()) -> [String] {
        let copiedAt = candidate.isCopied ? time(candidate.entry.date, now: now) : nil
        return [kind(of: candidate), sourceName(of: candidate), copiedAt].compactMap { $0 }
    }

    static func kind(of candidate: Candidate) -> String {
        let format = candidate.entry.filePaths.first.map(ClipboardContentClassifier.badge(forFilePath:)) ?? "PNG"
        let size = candidate.entry.imagePixelSize.map { "\(Int($0.width))×\(Int($0.height))" }
        return [format, size].compactMap { $0 }.joined(separator: " · ")
    }

    static func sourceName(of candidate: Candidate) -> String? {
        if let app = candidate.entry.sourceAppName, !app.isEmpty { return app }
        return candidate.isCopied ? nil : candidate.url?.lastPathComponent
    }

    /// The line under the large image: "PNG · 1170×2532 · Today 14:32"; an added file has no time.
    static func summary(of candidate: Candidate, now: Date = Date()) -> String {
        guard candidate.isCopied else { return kind(of: candidate) }
        let section = ClipboardFeed.section(for: candidate.entry.date, now: now, calendar: .current)
        let time = time(candidate.entry.date, now: now)
        return "\(kind(of: candidate)) · \(section == .earlier ? time : "\(section.title) \(time)")"
    }

    /// The line under a thumbnail: "Safari · 14:46", or the file's name.
    static func caption(of candidate: Candidate, now: Date = Date()) -> String {
        let copiedAt = candidate.isCopied ? time(candidate.entry.date, now: now) : nil
        let parts = [sourceName(of: candidate), copiedAt].compactMap { $0 }
        return parts.isEmpty ? kind(of: candidate) : parts.joined(separator: " · ")
    }

    /// The time for today and yesterday, whose rows are under a day's title; the date too before that.
    static func time(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLocalization.shared.locale
        let section = ClipboardFeed.section(for: date, now: now, calendar: calendar)
        formatter.setLocalizedDateFormatFromTemplate(section == .earlier ? "MMMdjmm" : "jmm")
        return formatter.string(from: date)
    }
}
