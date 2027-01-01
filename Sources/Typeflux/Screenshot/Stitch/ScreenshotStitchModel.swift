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
    /// The list's thumbnails fill a square this many pixels wide: its widest row, 140 points, at 2×.
    static let thumbnailSide = 280

    struct Item: Identifiable, Equatable {
        let id: UUID
        let image: CGImage
        let scale: CGFloat
        /// The file it came from, so picking can tell which copied images are in.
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
        /// What `image` shows, in the automatic canvas's unreduced pixels: the canvas, or the canvas and every
        /// image while the canvas is being resized.
        var extent: CGRect
        /// The canvas in the same coordinates.
        var canvasRect: CGRect
        /// Part of an image is outside the canvas.
        var cutsImages: Bool
        /// Rendered for a canvas being resized.
        var isAdjusting: Bool
        var showsUncroppedCanvas: Bool
        var outputScale: CGFloat
        var annotationGeometry: ScreenshotStitchAnnotationGeometry
    }

    /// An image for `arrange`: one already in the strip, or one to load.
    enum Slot {
        case item(UUID)
        case load(@Sendable () -> ScreenshotLoadedImage?)
    }

    /// Digits typed for the canvas's size and not applied yet; `nil` shows the size in effect.
    struct CanvasDraft: Equatable {
        var width: String?
        var height: String?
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
        var canvas: ScreenshotStitchCanvas?
        var marks: [ScreenshotStitchMark]
    }

    private struct Pair: Hashable {
        var upper: UUID
        var lower: UUID
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var settings: ScreenshotStitchSettings
    /// Per-image frames set by dragging or resizing in the preview, in unreduced output pixels.
    @Published private(set) var placements: [UUID: CGRect] = [:]
    /// The canvas size chosen by hand; `nil` fits the images.
    @Published private(set) var canvas: ScreenshotStitchCanvas?
    @Published private(set) var marks: [ScreenshotStitchMark] = []
    @Published private(set) var historyNotice: String?
    @Published var canvasDraft = CanvasDraft()
    /// The canvas is being dragged: the preview also shows, dimmed, what lies outside it.
    private(set) var isAdjustingCanvas = false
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
    /// Changes even if an edit is undone while its earlier export is in flight.
    private(set) var editRevision: UInt64 = 0
    private var undoStack: [(state: Snapshot, label: String)] = []
    private var redoStack: [(state: Snapshot, label: String)] = []
    /// Changes under the same key (one slider's drag) undo as one step.
    private var lastChangeKey: String?
    private var signatures: [UUID: ScrollFrameSignature?] = [:]
    private var matches: [Pair: ScreenshotStitchOverlap.Match?] = [:]
    private var overlapTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var needsRender = false
    private var showsUncroppedCanvas = false
    var isRenderingAnnotationGeometry: Bool { renderTask != nil || needsRender }
    /// Images being prepared, by request.
    private var addTasks: [UUID: Task<Void, Never>] = [:]

    private let toolStyles: ScreenshotToolStyleStore
    private let textMeasurer: (any ScreenshotTextHeightMeasuring)?
    private let sensitiveScanner: (any ScreenshotSensitiveInfoScanning)?
    private(set) lazy var markup = ScreenshotStitchAnnotationSession(model: self, styles: toolStyles,
        measurer: textMeasurer, scanner: sensitiveScanner)

    init(store: ScreenshotStitchSettingsStore = ScreenshotStitchSettingsStore(),
         toolStyles: ScreenshotToolStyleStore = ScreenshotToolStyleStore(),
         textMeasurer: (any ScreenshotTextHeightMeasuring)? = nil,
         sensitiveScanner: (any ScreenshotSensitiveInfoScanning)? = nil) {
        self.toolStyles = toolStyles
        self.textMeasurer = textMeasurer
        self.sensitiveScanner = sensitiveScanner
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

    /// Makes the strip `slots`, in order: images already in it keep their cuts and placements, the others are
    /// loaded off the main thread, and those not listed leave. It undoes as one step, except for the first images.
    /// - Parameter completion: called with how many images could not be loaded.
    func arrange(_ slots: [Slot], completion: @escaping (_ failures: Int) -> Void = { _ in }) {
        let slots = Array(slots.prefix(Self.maxItems))
        let known = Set(items.map(\.id))
        let loads = slots.compactMap { slot -> (@Sendable () -> ScreenshotLoadedImage?)? in
            if case let .load(load) = slot { load } else { nil }
        }
        pendingCount += loads.count
        let token = UUID()
        addTasks[token] = Task { [weak self] in
            let made = loads.isEmpty ? [] : await Task.detached(priority: .userInitiated) {
                loads.map { load in load().map { Item.make($0) } }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.addTasks[token] = nil
            self.pendingCount -= loads.count
            self.place(slots, loaded: made, known: known)
            completion(made.filter { $0 == nil }.count)
        }
    }

    private func place(_ slots: [Slot], loaded: [Item?], known: Set<UUID>) {
        var loaded = loaded[...]
        let current = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next = slots.compactMap { slot -> Item? in
            switch slot {
            case let .item(id): current[id]
            case .load: loaded.popFirst() ?? nil
            }
        }
        // Images that joined while the others loaded stay, after them.
        next += items.filter { !known.contains($0.id) }.prefix(max(0, Self.maxItems - next.count))
        guard next != items else { return }
        let isFirst = items.isEmpty && undoStack.isEmpty
        change {
            $0.items = next
            let ids = Set(next.map(\.id))
            $0.placements = $0.placements.filter { ids.contains($0.key) }
        }
        if isFirst {
            undoStack.removeAll()
            canUndo = false
        }
        if let selection, !next.contains(where: { $0.id == selection }) { self.selection = nil }
    }

    func remove(_ id: UUID) {
        guard items.contains(where: { $0.id == id }) else { return }
        change(label: "screenshot.stitch.remove") {
            $0.items.removeAll { $0.id == id }
            $0.placements[id] = nil
        }
        if selection == id { selection = nil }
    }

    func removeSelected() {
        if let selection { remove(selection) }
    }

    /// Moves the image at `source` so it ends up at `destination` in the new order.
    func move(from source: Int, to destination: Int) {
        guard items.indices.contains(source) else { return }
        let target = min(max(destination, 0), items.count - 1)
        guard target != source else { return }
        change(label: "screenshot.stitch.order") {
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

    /// Whether an image was cut, moved or resized by hand.
    func isAdjusted(_ id: UUID) -> Bool {
        placements[id] != nil || items.contains { $0.id == id && ($0.trimTop > 0 || $0.trimBottom > 0) }
    }

    /// Undoes everything done to an image by hand.
    func restore(_ id: UUID) {
        guard isAdjusted(id), let index = items.firstIndex(where: { $0.id == id }) else { return }
        change {
            $0.items[index].trimTop = 0
            $0.items[index].trimBottom = 0
            $0.placements[id] = nil
        }
    }

    // MARK: Manual layout

    /// The frame set by hand for `id`, if any; its coordinates are unreduced output pixels.
    func manualFrame(for id: UUID) -> CGRect? { placements[id] }

    /// Sets an image's manual frame; one drag's changes undo as one step. The frame is clamped to
    /// the canvas origin and at least one pixel, or on a canvas sized by hand so that part of the
    /// image stays on it, and the applied frame is returned.
    @discardableResult
    func setManualFrame(_ id: UUID, frame: CGRect) -> CGRect? {
        guard items.contains(where: { $0.id == id }),
              frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite else { return nil }
        let size = CGSize(width: max(1, frame.size.width), height: max(1, frame.size.height))
        let clamped: CGRect
        if canvas != nil {
            let bounds = canvasRect
            // Enough of the image stays in view to take hold of it again.
            let kept = CGSize(width: min(size.width, bounds.width / 10), height: min(size.height, bounds.height / 10))
            clamped = CGRect(x: min(max(frame.minX, bounds.minX + kept.width - size.width), bounds.maxX - kept.width),
                             y: min(max(frame.minY, bounds.minY + kept.height - size.height),
                                    bounds.maxY - kept.height),
                             width: size.width, height: size.height)
        } else {
            clamped = CGRect(origin: CGPoint(x: max(0, frame.minX), y: max(0, frame.minY)), size: size)
        }
        guard placements[id] != clamped else { return clamped }
        change(key: "placement.\(id)") { $0.placements[id] = clamped }
        return clamped
    }

    /// The image's current frame in the automatic canvas's unreduced pixels, including auto layout and manual
    /// overrides.
    func unreducedFrame(for id: UUID) -> CGRect? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let layout = unreducedLayout()
        guard layout.frames.indices.contains(index) else { return nil }
        return layout.frames[index].offsetBy(dx: layout.canvasOrigin.x, dy: layout.canvasOrigin.y)
    }

    /// The layout at full size, even past `ScreenshotStitchLayout.maxDimension`.
    private func unreducedLayout() -> ScreenshotStitchLayout {
        ScreenshotStitchRenderer.layout(fullPieces(), settings: settings, scale: outputScale,
                                        maxDimension: .greatestFiniteMagnitude, manualFrames: manualFrames,
                                        customCanvas: canvas)
    }

    private var manualFrames: [CGRect?] { items.map { placements[$0.id] } }

    // MARK: Canvas

    /// The canvas in the automatic canvas's unreduced pixels, whose origin is zero.
    var canvasRect: CGRect {
        let layout = unreducedLayout()
        return CGRect(origin: layout.canvasOrigin, size: layout.unreducedCanvas)
    }

    /// The automatic canvas's size without images moved by hand, which a chosen canvas is placed against.
    private var baseCanvasSize: CGSize {
        ScreenshotStitchRenderer.layout(fullPieces(), settings: settings, scale: outputScale,
                                        maxDimension: .greatestFiniteMagnitude).unreducedCanvas
    }

    /// The longest side the canvas can be given.
    var maximumCanvasSide: CGFloat { ScreenshotStitchCanvas.maximumSide(for: baseCanvasSize) }

    /// A typed size: the canvas is centered on the images. The size already shown changes nothing.
    func setCanvasSize(width: CGFloat? = nil, height: CGFloat? = nil) {
        guard !items.isEmpty else { return }
        let current = canvasRect.size, maximum = maximumCanvasSide
        let size = CGSize(width: width.map { ScreenshotStitchCanvas.clamped($0, maximum: maximum) } ?? current.width,
                          height: height.map { ScreenshotStitchCanvas.clamped($0, maximum: maximum) }
                              ?? current.height)
        guard size != current else { return }
        change { $0.canvas = ScreenshotStitchCanvas(size: size) }
    }

    /// Applies the digits typed so far; an empty field keeps its size.
    func commitCanvasDraft() {
        let draft = canvasDraft
        guard draft != CanvasDraft() else { return }
        canvasDraft = CanvasDraft()
        func side(_ text: String?) -> CGFloat? { text.flatMap { Double($0) }.map { CGFloat($0) } }
        setCanvasSize(width: side(draft.width), height: side(draft.height))
    }

    /// A canvas dragged to `rect`; one drag's changes undo as one step.
    func setCanvasRect(_ rect: CGRect) {
        guard !items.isEmpty, rect != canvasRect else { return }
        let next = ScreenshotStitchCanvas.covering(rect, in: baseCanvasSize)
        change(key: "canvas", label: "screenshot.edit.crop") { $0.canvas = next }
    }

    /// Back to the canvas that fits the images.
    func fitCanvas() {
        canvasDraft = CanvasDraft()
        guard canvas != nil else { return }
        change { $0.canvas = nil }
    }

    func beginCanvasAdjustment() {
        guard !isAdjustingCanvas else { return }
        commitCanvasDraft()
        isAdjustingCanvas = true
        lastChangeKey = nil
    }

    func endCanvasAdjustment() {
        guard isAdjustingCanvas else { return }
        isAdjustingCanvas = false
        lastChangeKey = nil
        render()
    }

    // MARK: Settings

    /// Applies a change to the settings; changes under the same `key` (one slider's drag) undo as one step.
    func update(key: String? = nil, label: String = "screenshot.stitch.layoutSection", _ body: (inout ScreenshotStitchSettings) -> Void) {
        var next = settings
        body(&next)
        next = next.normalized
        guard next != settings else { return }
        let rearranges = next.mode != settings.mode || next.arrangement != settings.arrangement
            || next.columns != settings.columns || next.uniformSize != settings.uniformSize
        let resetsLayout = rearranges || next.spacing != settings.spacing
            || next.frame.padding != settings.frame.padding
        change(key: key, label: label) {
            $0.settings = next
            if resetsLayout { $0.placements.removeAll() }
            // The size stays; which part of the old arrangement it covered means nothing in a new one.
            if rearranges { $0.canvas?.offset = .zero }
        }
    }

    /// Back to the default settings, without hand-made cuts, placements or canvas; the images stay.
    func reset() {
        canvasDraft = CanvasDraft()
        change {
            $0.settings = ScreenshotStitchSettings()
            $0.placements.removeAll()
            $0.canvas = nil
            for index in $0.items.indices {
                $0.items[index].trimTop = 0
                $0.items[index].trimBottom = 0
            }
        }
    }

    // MARK: Undo

    var undoLabel: String? { undoStack.last?.label }
    var redoLabel: String? { redoStack.last?.label }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append((snapshot, last.label))
        apply(last.state)
        historyNotice = L("screenshot.stitch.undid", L(last.label))
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((snapshot, next.label))
        apply(next.state)
        historyNotice = L("screenshot.stitch.redid", L(next.label))
    }

    func endCoalescingChanges() { lastChangeKey = nil }

    func replaceMarks(_ marks: [ScreenshotStitchMark], label: String, key: String? = nil,
                      recordingUndo: Bool = true) {
        guard marks != self.marks else { return }
        if recordingUndo {
            change(key: key, label: label) { $0.marks = marks }
        } else {
            editRevision &+= 1
            self.marks = marks
        }
    }

    private var snapshot: Snapshot {
        Snapshot(items: items, settings: settings, placements: placements, canvas: canvas, marks: marks)
    }

    private func apply(_ snapshot: Snapshot, key: String? = nil) {
        editRevision &+= 1
        lastChangeKey = key
        let layoutChanged = items != snapshot.items || settings != snapshot.settings
            || placements != snapshot.placements || canvas != snapshot.canvas
        marks = snapshot.marks
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        guard layoutChanged else { return }
        items = snapshot.items
        settings = snapshot.settings
        placements = snapshot.placements
        canvas = snapshot.canvas
        if let selection, !items.contains(where: { $0.id == selection }) { self.selection = nil }
        didChange()
    }

    private func change(key: String? = nil, label: String = "screenshot.stitch.layoutSection",
                        _ body: (inout Snapshot) -> Void) {
        let before = snapshot
        var after = before
        body(&after)
        let ids = Set(after.items.map(\.id))
        if before.items.map(\.id) != after.items.map(\.id) {
            after.marks = after.marks.compactMap { mark in
                var kept = mark
                kept.fragments.removeAll { $0.owner.map { !ids.contains($0) } ?? false }
                return kept.fragments.isEmpty ? nil : kept
            }
        }
        if key == nil || key != lastChangeKey {
            undoStack.append((before, label))
            if undoStack.count > ScreenshotAnnotationDocument.historyLimit { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        historyNotice = nil
        apply(after, key: key)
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
                                                   manualFrames: manualFrames, customCanvas: canvas)
        let longest = max(full.canvas.width, full.canvas.height)
        let factor = min(1, Self.previewMaxDimension / max(longest, 1))
        let layout = ScreenshotStitchLayout(
            canvas: CGSize(width: max(1, (full.canvas.width * factor).rounded()),
                           height: max(1, (full.canvas.height * factor).rounded())),
            frames: full.frames.map { CGRect(x: $0.minX * factor, y: $0.minY * factor,
                                             width: $0.width * factor, height: $0.height * factor) },
            reduction: full.reduction * factor, unreducedCanvas: full.unreducedCanvas
        )
        return (previewPieces(), layout, full)
    }

    private func previewPieces() -> [ScreenshotStitchRenderer.Piece] {
        zip(items, trims()).map { item, trim in
            ScreenshotStitchRenderer.Piece(image: item.preview,
                                           trimTop: Int((CGFloat(trim.top) * item.previewFactor).rounded()),
                                           trimBottom: Int((CGFloat(trim.bottom) * item.previewFactor).rounded()))
        }
    }

    /// While the canvas is dragged: a layout around the canvas and every image, and the canvas within it, both
    /// scaled to the preview.
    private func adjustingLayout(extent: CGRect) -> (layout: ScreenshotStitchLayout, exportRect: CGRect) {
        let unreduced = unreducedLayout(), origin = unreduced.canvasOrigin
        let factor = min(1, Self.previewMaxDimension / max(extent.width, extent.height, 1))
        func scaled(_ rect: CGRect) -> CGRect {
            CGRect(x: (rect.minX + origin.x - extent.minX) * factor, y: (rect.minY + origin.y - extent.minY) * factor,
                   width: rect.width * factor, height: rect.height * factor)
        }
        let layout = ScreenshotStitchLayout(
            canvas: CGSize(width: max(1, (extent.width * factor).rounded()),
                           height: max(1, (extent.height * factor).rounded())),
            frames: unreduced.frames.map(scaled), reduction: factor, unreducedCanvas: extent.size
        )
        return (layout, scaled(CGRect(origin: .zero, size: unreduced.unreducedCanvas)))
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
        let canvasRect = CGRect(origin: input.full.canvasOrigin, size: input.full.unreducedCanvas)
        var extent = canvasRect, layout = input.layout, exportRect: CGRect?
        let uncropped = showsUncroppedCanvas
        if isAdjustingCanvas || uncropped {
            extent = items.compactMap { unreducedFrame(for: $0.id) }.reduce(canvasRect) { $0.union($1) }
            if uncropped { extent = extent.union(CGRect(origin: .zero, size: baseCanvasSize)) }
            let adjusting = adjustingLayout(extent: extent)
            layout = adjusting.layout
            exportRect = uncropped ? nil : adjusting.exportRect
        }
        let shown = (layout: layout, exportRect: exportRect, extent: extent)
        let geometry = annotationGeometry(layout: layout, extent: extent, scale: scale)
        renderTask = Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            let image = await Task.detached(priority: .userInitiated) {
                try? ScreenshotStitchRenderer.render(input.pieces, layout: shown.layout, settings: settings,
                                                     scale: scale, exportRect: shown.exportRect)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.lastRenderDuration = clock.now - start
            self.renderTask = nil
            if let image {
                self.preview = Preview(image: image, ids: ids, frames: shown.layout.frames,
                                       outputSize: input.full.canvas,
                                       unreducedOutputSize: input.full.unreducedCanvas,
                                       isReduced: input.full.isReduced, extent: shown.extent,
                                       canvasRect: canvasRect, cutsImages: input.full.cutsImages,
                                       isAdjusting: shown.exportRect != nil, showsUncroppedCanvas: uncropped,
                                       outputScale: scale, annotationGeometry: geometry)
            }
            if self.needsRender { self.render() }
        }
    }

    func showUncroppedPreview(_ show: Bool) {
        guard show != showsUncroppedCanvas else { return }
        showsUncroppedCanvas = show
        render()
    }

    private func annotationGeometry(layout: ScreenshotStitchLayout, extent: CGRect,
                                    scale: CGFloat) -> ScreenshotStitchAnnotationGeometry {
        let cuts = trims()
        return ScreenshotStitchAnnotationGeometry(size: layout.canvas, extent: extent, frames: layout.frames,
            ids: items.map(\.id), trims: cuts.map(\.top),
            sourceSizes: items.map { CGSize(width: $0.image.width, height: $0.image.height) },
            visibleHeights: zip(items, cuts).map { $0.image.height - $1.top - $1.bottom },
            pixelsPerPoint: max(scale * layout.reduction, .leastNonzeroMagnitude), outputScale: scale)
    }

    /// The joined image and its marks at full size, rendered off the main thread.
    func export() async -> (image: CGImage, scale: CGFloat)? {
        commitCanvasDraft()
        guard canExport else { return nil }
        isExporting = true
        defer { isExporting = false }
        let pieces = fullPieces(), settings = settings, scale = outputScale
        let layout = ScreenshotStitchRenderer.layout(pieces, settings: settings, scale: scale,
                                                    manualFrames: manualFrames, customCanvas: canvas)
        let extent = CGRect(origin: layout.canvasOrigin, size: layout.unreducedCanvas)
        let geometry = annotationGeometry(layout: layout, extent: extent, scale: scale)
        let projected = marks.flatMap { $0.project(in: geometry) }
        let annotations = projected.map(\.annotation)
        let clips = Dictionary(uniqueKeysWithValues: projected.compactMap { projection in
            projection.clip.map { (projection.annotation.id, $0) }
        })
        let notes = ScreenshotCounterNote.entries(in: annotations, crop: geometry.bounds)
        let image = await Task.detached(priority: .userInitiated) {
            guard let base = try? ScreenshotStitchRenderer.render(pieces, layout: layout, settings: settings,
                                                                  scale: scale) else { return nil as CGImage? }
            guard !annotations.isEmpty else { return base }
            let display = ScreenSnapshot.Display(id: 0, frame: geometry.bounds, scale: scale, image: base)
            guard let rendered = try? ScreenshotRenderer.render(display, crop: geometry.bounds,
                                                                annotations: annotations, mosaicClips: clips)
            else { return nil }
            guard !notes.isEmpty else { return rendered }
            let footer = ScreenshotCounterNoteLayout(notes: notes, width: CGFloat(rendered.width) / scale)
            return try? footer.appending(to: rendered, scale: scale,
                                         dark: ScreenshotCounterNoteLayout.prefersDarkBackground(base, scale: scale))
        }.value
        guard !Task.isCancelled else { return nil }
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
