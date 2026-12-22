import Foundation

/// Picking images to stitch: ⌘-click adds an image to the pick (numbered in order) or takes it out,
/// ⇧-click picks the range from the anchor, ⇧-drag picks every image the marquee touches, and ⌘J
/// opens the picked images (or the selected entry's) in the stitch panel.
extension ClipboardPanelModel {
    /// Whether the entry at `index` is an available image that can join the stitch pick.
    func canStitch(at index: Int) -> Bool {
        guard visibleEntries.indices.contains(index) else { return false }
        let entry = visibleEntries[index]
        return !entry.imageURLs.isEmpty && !isMarkedMissing(entry)
    }

    /// The 1-based place of `entry` in the pick, if it is picked.
    func stitchOrder(of entry: ClipboardEntry) -> Int? {
        stitchSelection.firstIndex(of: entry.id).map { $0 + 1 }
    }

    /// ⌘-click: adds an image entry to the pick or takes it out; other entries are left alone.
    func toggleStitch(at index: Int) {
        guard canStitch(at: index) else { return }
        let entry = visibleEntries[index]
        stitchRangeBase = nil
        stitchAnchorID = entry.id
        if let position = stitchSelection.firstIndex(of: entry.id) {
            stitchSelection.remove(at: position)
        } else if stitchSelection.count < ScreenshotStitchModel.maxItems {
            stitchSelection.append(entry.id)
        }
    }

    /// ⇧-click: picks the images from the anchor through `index`, replacing the previous range
    /// while keeping picks made before it began.
    func extendStitch(to index: Int) {
        guard visibleEntries.indices.contains(index) else { return }
        let anchorIndex = stitchAnchorIndex ?? (canStitch(at: selectedIndex) ? selectedIndex : index)
        if stitchAnchorIndex == nil {
            stitchAnchorID = visibleEntries[anchorIndex].id
        }
        if stitchRangeBase == nil { stitchRangeBase = stitchSelection }
        let bounds = min(anchorIndex, index) ... max(anchorIndex, index)
        var selection = Array((stitchRangeBase ?? []).prefix(ScreenshotStitchModel.maxItems))
        for position in bounds where canStitch(at: position) {
            let id = visibleEntries[position].id
            guard selection.count < ScreenshotStitchModel.maxItems else { break }
            if !selection.contains(id) { selection.append(id) }
        }
        stitchSelection = selection
    }

    /// ⇧-drag: picks every image whose frame along the scroll axis intersects `span`, replacing
    /// the previous range while keeping picks made before it began.
    func selectStitch(overlapping frames: [Int: ClosedRange<CGFloat>], span: ClosedRange<CGFloat>) {
        if stitchRangeBase == nil { stitchRangeBase = stitchSelection }
        var selection = Array((stitchRangeBase ?? []).prefix(ScreenshotStitchModel.maxItems))
        let overlapping = frames
            .filter { $0.value.upperBound >= span.lowerBound && $0.value.lowerBound <= span.upperBound }
            .map(\.key)
            .sorted()
        for position in overlapping where canStitch(at: position) {
            let id = visibleEntries[position].id
            guard selection.count < ScreenshotStitchModel.maxItems else { break }
            if !selection.contains(id) { selection.append(id) }
        }
        if stitchAnchorIndex == nil, let first = overlapping.first(where: { canStitch(at: $0) }) {
            stitchAnchorID = visibleEntries[first].id
        }
        stitchSelection = selection
    }

    func clearStitchSelection() {
        stitchSelection = []
        stitchAnchorID = nil
        stitchRangeBase = nil
    }

    /// The picked images' files in pick order; an entry with several images adds all of them.
    var stitchURLs: [URL] {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return stitchSelection.compactMap { byID[$0] }.flatMap(\.imageURLs)
    }

    /// Hands the pick, or `fallback`'s images when nothing is picked, to the stitch panel.
    /// - Returns: whether anything was handed over.
    @discardableResult
    func stitchPicked(fallback: ClipboardEntry?) -> Bool {
        let urls = stitchSelection.isEmpty ? fallback?.imageURLs ?? [] : stitchURLs
        guard !urls.isEmpty, let onStitch else { return false }
        stitchSelection = []
        stitchAnchorID = nil
        stitchRangeBase = nil
        onStitch(urls)
        return true
    }

    private var stitchAnchorIndex: Int? {
        guard let anchor = stitchAnchorID else { return nil }
        return visibleEntries.firstIndex { $0.id == anchor }
    }
}
