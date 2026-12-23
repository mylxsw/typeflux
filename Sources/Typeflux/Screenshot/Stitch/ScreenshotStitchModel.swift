import CoreGraphics
import Foundation

/// The stitch panel's state: the images in order, how they are joined, the undo history, and the preview.
///
/// Everything heavy runs off the main thread: making small copies of added images, finding overlaps and
/// rendering the preview (one render at a time; changes made meanwhile are rendered once it ends). The
/// preview draws small copies with the same renderer and a proportionally scaled layout, so it shows exactly
/// what is copied or saved.
@MainActor
final class ScreenshotStitchModel: ObservableObject { // swiftlint:disable:this type_body_length
    static let maxItems = 20
    /// The preview's longest side in pixels.
    static let previewMaxDimension: CGFloat = 1600
    static let itemPreviewMaxDimension = 1200
    /// The strip's thumbnails fill a square this many pixels wide (56 points at 2×, with room to spare).
    static let thumbnailSide = 128

    struct Item: Identifiable, Equatable {
        let id: UUID
        let image: CGImage
        let scale: CGFloat
        /// The file it came from, so the add menu can tell which clipboard images are in.
        var url: URL?
        /// A copy no longer than `itemPreviewMaxDimension`, and its size relative to `image`.
        let preview: CGImage
        let previewFactor: CGFloat
        /// For the strip.
        let thumbnail: CGImage
        /// Rows cut by hand from the top and the bottom, in `image` pixels.
        var trimTop = 0
        var trimBottom = 0

        static func make(_ loaded: ScreenshotLoadedImage, id: UUID = UUID()) -> Item {
            let preview = ScreenshotStitchRenderer.thumbnail(of: loaded.image, maxDimension: itemPreviewMaxDimension)
            let thumbnail = ScreenshotStitchRenderer.thumbnail(
                of: preview.image,
                maxDimension: ScreenshotImageLoader.longestSide(filling: thumbnailSide, width: preview.image.width,
                                                               height: preview.image.height)
            )
            return Item(id: id, image: loaded.image, scale: max(loaded.scale, 1), url: loaded.url,
                        preview: preview.image,
                        previewFactor: preview.factor, thumbnail: thumbnail.image)
        }

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.id == rhs.id && lhs.trimTop == rhs.trimTop && lhs.trimBottom == rhs.trimBottom
        }
    }

    /// The rendered preview and where each image is in it.
    struct Preview {
        var image: CGImage
        /// The images shown, in order; they may lag behind `items` while a render runs.
        var ids: [UUID]
        /// One frame per item, in preview pixels from the top left.
        var frames: [CGRect]
        /// The result's size in pixels.
        var outputSize: CGSize
        /// The result's size before the `maxDimension` reduction; manual frames live in these pixels.
        var unreducedOutputSize: CGSize
        /// The result was scaled down to stay within `ScreenshotStitchLayout.maxDimension`.
        var isReduced: Bool
    }

    /// What overlap removal found, for the note under its switch.
    enum OverlapSummary: Equatable {
        case off
        case checking
        /// `seams` joins lost `rows` repeated pixel rows.
        case removed(seams: Int, rows: Int)
        case noRepeats
    }

    private struct Snapshot {
        var items: [Item]
        var settings: ScreenshotStitchSettings
        var placements: [UUID: CGRect] = [:]
    }

    private struct Pair: Hashable {
        var upper: UUID
        var lower: UUID
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var settings: ScreenshotStitchSettings
    /// Per-image frames set by dragging or resizing in the preview, in unreduced output pixels.
    @Published private(set) var placements: [UUID: CGRect] = [:]
    @Published var selection: UUID?
    @Published private(set) var preview: Preview?
    /// Images being prepared to join the strip.
    @Published private(set) var pendingCount = 0
    @Published private(set) var isExporting = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// The last render's time, for the panel's diagnostics and tests.
    private(set) var lastRenderDuration: Duration?

    private let store: ScreenshotStitchSettingsStore
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    /// Changes under the same key (one slider's drag) undo as one step.
    private var lastChangeKey: String?
    private var signatures: [UUID: ScrollFrameSignature?] = [:]
    private var matches: [Pair: ScreenshotStitchOverlap.Match?] = [:]
    private var overlapTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var needsRender = false
    /// Images being prepared, by request.
    private var addTasks: [UUID: Task<Void, Never>] = [:]

    init(store: ScreenshotStitchSettingsStore = ScreenshotStitchSettingsStore()) {
        self.store = store
        settings = store.load()
    }

    var isEmpty: Bool { items.isEmpty }
    var canExport: Bool { !items.isEmpty && !isExporting && pendingCount == 0 }
    var remainingCapacity: Int { max(0, Self.maxItems - items.count - pendingCount) }

    // MARK: Images

    /// Adds images after the last one; returns how many fit.
    @discardableResult
    func add(_ images: [ScreenshotLoadedImage]) -> Int {
        let accepted = Array(images.prefix(remainingCapacity))
        guard !accepted.isEmpty else { return 0 }
        pendingCount += accepted.count
        let token = UUID()
        addTasks[token] = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { accepted.map { Item.make($0) } }.value
            guard let self, !Task.isCancelled else { return }
            self.addTasks[token] = nil
            self.pendingCount -= accepted.count
            self.change { $0.items.append(contentsOf: made) }
        }
        return accepted.count
    }

    /// Adds already prepared items at once; for tests and for images made on the main thread.
    func insert(_ made: [Item]) {
        let accepted = Array(made.prefix(remainingCapacity))
        guard !accepted.isEmpty else { return }
        change { $0.items.append(contentsOf: accepted) }
    }

    func remove(_ id: UUID) {
        guard items.contains(where: { $0.id == id }) else { return }
        change {
            $0.items.removeAll { $0.id == id }
            $0.placements[id] = nil
        }
        if selection == id { selection = nil }
    }

    /// Whether an image from `url` is in the strip.
    func contains(_ url: URL) -> Bool {
        items.contains { $0.url?.standardizedFileURL == url.standardizedFileURL }
    }

    /// Takes out every image from `url`.
    func remove(url: URL) {
        let ids = items.filter { $0.url?.standardizedFileURL == url.standardizedFileURL }.map(\.id)
        guard !ids.isEmpty else { return }
        change {
            $0.items.removeAll { ids.contains($0.id) }
            for id in ids { $0.placements[id] = nil }
        }
        if let selection, ids.contains(selection) { self.selection = nil }
    }

    func removeSelected() {
        if let selection { remove(selection) }
    }

    /// Moves the image at `source` so it ends up at `destination` in the new order.
    func move(from source: Int, to destination: Int) {
        guard items.indices.contains(source) else { return }
        let target = min(max(destination, 0), items.count - 1)
        guard target != source else { return }
        change {
            let item = $0.items.remove(at: source)
            $0.items.insert(item, at: target)
        }
    }

    /// Cuts rows from an image's top and bottom by hand; a drag of the same edge undoes as one step.
    func setTrim(_ id: UUID, top: Int, bottom: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let height = items[index].image.height
        let top = min(max(top, 0), height - 1)
        let bottom = min(max(bottom, 0), height - top - 1)
        guard items[index].trimTop != top || items[index].trimBottom != bottom else { return }
        change(key: "trim.\(id)") {
            $0.items[index].trimTop = top
            $0.items[index].trimBottom = bottom
        }
    }

    // MARK: Manual layout

    /// The frame set by hand for `id`, if any; its coordinates are unreduced output pixels.
    func manualFrame(for id: UUID) -> CGRect? { placements[id] }

    /// Sets an image's manual frame; one drag's changes undo as one step. The frame is clamped to
    /// the canvas origin and at least one pixel, and the applied frame is returned.
    @discardableResult
    func setManualFrame(_ id: UUID, frame: CGRect) -> CGRect? {
        guard items.contains(where: { $0.id == id }),
              frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite else { return nil }
        let clamped = CGRect(x: max(0, frame.minX), y: max(0, frame.minY),
                             width: max(1, frame.size.width), height: max(1, frame.size.height))
        guard placements[id] != clamped else { return clamped }
        change(key: "placement.\(id)") { $0.placements[id] = clamped }
        return clamped
    }

    /// The image's current frame in unreduced output pixels, including auto layout and manual overrides.
    func unreducedFrame(for id: UUID) -> CGRect? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let layout = ScreenshotStitchRenderer.layout(fullPieces(), settings: settings, scale: outputScale,
                                                     maxDimension: .greatestFiniteMagnitude,
                                                     manualFrames: manualFrames)
        guard layout.frames.indices.contains(index) else { return nil }
        return layout.frames[index]
    }

    private var manualFrames: [CGRect?] { items.map { placements[$0.id] } }

    // MARK: Settings

    /// Applies a change to the settings; changes under the same `key` (one slider's drag) undo as one step.
    func update(key: String? = nil, _ body: (inout ScreenshotStitchSettings) -> Void) {
        var next = settings
        body(&next)
        next = next.normalized
        guard next != settings else { return }
        let resetsLayout = next.mode != settings.mode || next.arrangement != settings.arrangement
            || next.columns != settings.columns || next.uniformSize != settings.uniformSize
            || next.spacing != settings.spacing || next.frame.padding != settings.frame.padding
        change(key: key) {
            $0.settings = next
            if resetsLayout { $0.placements.removeAll() }
        }
    }

    /// Back to the default settings, without hand-made cuts or placements; the images stay.
    func reset() {
        change {
            $0.settings = ScreenshotStitchSettings()
            $0.placements.removeAll()
            for index in $0.items.indices {
                $0.items[index].trimTop = 0
                $0.items[index].trimBottom = 0
            }
        }
    }

    // MARK: Undo

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(Snapshot(items: items, settings: settings, placements: placements))
        apply(last)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(items: items, settings: settings, placements: placements))
        apply(next)
    }

    private func apply(_ snapshot: Snapshot) {
        lastChangeKey = nil
        items = snapshot.items
        settings = snapshot.settings
        placements = snapshot.placements
        if let selection, !items.contains(where: { $0.id == selection }) { self.selection = nil }
        didChange()
    }

    private func change(key: String? = nil, _ body: (inout Snapshot) -> Void) {
        let before = Snapshot(items: items, settings: settings, placements: placements)
        var after = before
        body(&after)
        if key == nil || key != lastChangeKey {
            undoStack.append(before)
            redoStack.removeAll()
        }
        lastChangeKey = key
        items = after.items
        settings = after.settings
        placements = after.placements
        didChange()
    }

    private func didChange() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        store.save(settings)
        findOverlaps()
        render()
    }

    // MARK: Overlaps

    var overlapSummary: OverlapSummary? {
        guard settings.canRemoveOverlap else { return nil }
        guard settings.removesOverlap else { return .off }
        let pairs = adjacentPairs
        guard pairs.allSatisfy({ matches.keys.contains($0) }) else { return .checking }
        let found = pairs.compactMap { matches[$0] ?? nil }
        guard !found.isEmpty else { return .noRepeats }
        return .removed(seams: found.count, rows: found.reduce(0) { $0 + $1.lowerTrimTop + $1.upperTrimBottom })
    }

    private var adjacentPairs: [Pair] {
        zip(items, items.dropFirst()).map { Pair(upper: $0.id, lower: $1.id) }
    }

    /// Looks for repeated rows between neighbours not checked yet, off the main thread.
    private func findOverlaps() {
        guard settings.removesOverlapNow, overlapTask == nil else { return }
        let missing = adjacentPairs.filter { !matches.keys.contains($0) }
        guard !missing.isEmpty else { return }
        let byID = Dictionary(items.map { ($0.id, $0.image) }, uniquingKeysWith: { first, _ in first })
        let known = signatures
        overlapTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                var signatures = known
                var found: [Pair: ScreenshotStitchOverlap.Match?] = [:]
                func signature(_ id: UUID) -> ScrollFrameSignature? {
                    if let cached = signatures[id] { return cached }
                    let made = byID[id].flatMap(ScreenshotStitchOverlap.signature(of:))
                    signatures[id] = made
                    return made
                }
                for pair in missing {
                    guard let upper = signature(pair.upper), let lower = signature(pair.lower) else {
                        found[pair] = .some(nil)
                        continue
                    }
                    found[pair] = .some(ScreenshotStitchOverlap.match(upper: upper, lower: lower))
                }
                return (signatures, found)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.overlapTask = nil
            self.signatures.merge(result.0) { _, new in new }
            self.matches.merge(result.1) { _, new in new }
            self.objectWillChange.send()
            // Items may have changed meanwhile: look again, then show the result.
            self.findOverlaps()
            self.render()
        }
    }

    /// Every image's cut rows in its own pixels: what was cut by hand, or more where it repeats its neighbour.
    func trims() -> [(top: Int, bottom: Int)] {
        let removes = settings.removesOverlapNow
        return items.enumerated().map { index, item in
            var top = item.trimTop, bottom = item.trimBottom
            if removes, index > 0, let match = matches[Pair(upper: items[index - 1].id, lower: item.id)] ?? nil {
                top = max(top, match.lowerTrimTop)
            }
            if removes, index + 1 < items.count,
               let match = matches[Pair(upper: item.id, lower: items[index + 1].id)] ?? nil {
                bottom = max(bottom, match.upperTrimBottom)
            }
            return (top, bottom)
        }
    }

    // MARK: Rendering

    var outputScale: CGFloat { ScreenshotStitchRenderer.outputScale(items.map(\.scale)) }

    /// The full-size pieces and their layout.
    func fullPieces() -> [ScreenshotStitchRenderer.Piece] {
        zip(items, trims()).map {
            ScreenshotStitchRenderer.Piece(image: $0.image, trimTop: $1.top, trimBottom: $1.bottom)
        }
    }

    // swiftlint:disable large_tuple
    /// The preview's pieces (small copies, cuts scaled to match) and the full layout scaled to the preview.
    func previewInput() -> (pieces: [ScreenshotStitchRenderer.Piece], layout: ScreenshotStitchLayout,
                            full: ScreenshotStitchLayout)? {
    // swiftlint:enable large_tuple
        guard !items.isEmpty else { return nil }
        let full = ScreenshotStitchRenderer.layout(fullPieces(), settings: settings, scale: outputScale,
                                                   manualFrames: manualFrames)
        let longest = max(full.canvas.width, full.canvas.height)
        let factor = min(1, Self.previewMaxDimension / max(longest, 1))
        let layout = ScreenshotStitchLayout(
            canvas: CGSize(width: max(1, (full.canvas.width * factor).rounded()),
                           height: max(1, (full.canvas.height * factor).rounded())),
            frames: full.frames.map { CGRect(x: $0.minX * factor, y: $0.minY * factor,
                                             width: $0.width * factor, height: $0.height * factor) },
            reduction: full.reduction * factor, unreducedCanvas: full.unreducedCanvas
        )
        let pieces = zip(items, trims()).map { item, trim in
            ScreenshotStitchRenderer.Piece(image: item.preview,
                                           trimTop: Int((CGFloat(trim.top) * item.previewFactor).rounded()),
                                           trimBottom: Int((CGFloat(trim.bottom) * item.previewFactor).rounded()))
        }
        return (pieces, layout, full)
    }

    /// Renders the preview off the main thread; changes made meanwhile are rendered once it ends.
    func render() {
        guard renderTask == nil else { needsRender = true; return }
        needsRender = false
        guard let input = previewInput() else {
            preview = nil
            return
        }
        let settings = settings, scale = outputScale, ids = items.map(\.id)
        renderTask = Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            let image = await Task.detached(priority: .userInitiated) {
                try? ScreenshotStitchRenderer.render(input.pieces, layout: input.layout, settings: settings,
                                                     scale: scale)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.lastRenderDuration = clock.now - start
            self.renderTask = nil
            if let image {
                self.preview = Preview(image: image, ids: ids, frames: input.layout.frames,
                                       outputSize: input.full.canvas,
                                       unreducedOutputSize: input.full.unreducedCanvas,
                                       isReduced: input.full.isReduced)
            }
            if self.needsRender { self.render() }
        }
    }

    /// The joined image at full size, rendered off the main thread.
    func export() async -> (image: CGImage, scale: CGFloat)? {
        guard canExport else { return nil }
        isExporting = true
        defer { isExporting = false }
        let pieces = fullPieces(), settings = settings, scale = outputScale, manual = manualFrames
        let image = await Task.detached(priority: .userInitiated) {
            try? ScreenshotStitchRenderer.render(pieces, settings: settings, scale: scale, manualFrames: manual)
        }.value
        return image.map { ($0, scale) }
    }

    /// Waits for every add, overlap search and render started so far, and those they start.
    func settle() async {
        while let task = addTasks.values.first ?? overlapTask ?? renderTask {
            await task.value
        }
    }

    /// Stops background work; the panel is closing.
    func cancelWork() {
        addTasks.values.forEach { $0.cancel() }
        addTasks.removeAll()
        pendingCount = 0
        overlapTask?.cancel()
        overlapTask = nil
        renderTask?.cancel()
        renderTask = nil
        needsRender = false
    }
}
