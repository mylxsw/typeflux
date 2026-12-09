import Foundation

/// Picking images to stitch: ⌘-click adds an image to the pick (numbered in order) or takes it out,
/// ⌘J opens the picked images (or the selected entry's) in the stitch panel.
extension ClipboardPanelModel {
    /// The 1-based place of `entry` in the pick, if it is picked.
    func stitchOrder(of entry: ClipboardEntry) -> Int? {
        stitchSelection.firstIndex(of: entry.id).map { $0 + 1 }
    }

    /// ⌘-click: adds an image entry to the pick or takes it out; other entries are left alone.
    func toggleStitch(at index: Int) {
        guard visibleEntries.indices.contains(index) else { return }
        let entry = visibleEntries[index]
        guard !entry.imageURLs.isEmpty, !isMarkedMissing(entry) else { return }
        if let position = stitchSelection.firstIndex(of: entry.id) {
            stitchSelection.remove(at: position)
        } else if stitchSelection.count < ScreenshotStitchModel.maxItems {
            stitchSelection.append(entry.id)
        }
    }

    func clearStitchSelection() {
        stitchSelection = []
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
        onStitch(urls)
        return true
    }
}
