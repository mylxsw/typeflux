import AppKit

/// Recent sent attachments outlive their lazy transcript rows within one presentation.
@MainActor
final class AskSentAttachmentPreviewCache {
    struct Key: Equatable {
        let messageID: String
        let attachmentID: String
    }

    private struct Entry {
        let key: Key
        let source: String
        let image: NSImage
        let bytes: Int
        let authorize: @MainActor () -> Bool
    }

    private let byteLimit: Int
    private let countLimit: Int
    private var entries: [Entry] = []

    init(byteLimit: Int = 24 * 1024 * 1024, countLimit: Int = 12) {
        self.byteLimit = byteLimit
        self.countLimit = countLimit
    }

    func image(for key: Key, source: String, touch: Bool) -> NSImage? {
        guard let entry = entries.first(where: { $0.key == key && $0.source == source }),
              entry.authorize() else { return nil }
        if touch, let index = entries.firstIndex(where: { $0.key == key && $0.image === entry.image }) {
            let used = entries.remove(at: index)
            entries.append(used)
        }
        return entry.image
    }

    func store(_ image: NSImage, raster: CGImage, for key: Key, source: String,
               authorize: @escaping @MainActor () -> Bool) {
        entries.removeAll { $0.key == key }
        let sourceBytes = source.utf8.count
        guard sourceBytes < byteLimit, countLimit > 0, raster.height > 0,
              raster.bytesPerRow <= (byteLimit - sourceBytes) / raster.height else { return }
        let bytes = sourceBytes + raster.bytesPerRow * raster.height
        entries.append(Entry(key: key, source: source, image: image, bytes: bytes, authorize: authorize))
        var total = entries.reduce(0) { $0 + $1.bytes }
        while entries.count > countLimit || total > byteLimit {
            total -= entries.removeFirst().bytes
        }
    }

    func removeAll() { entries.removeAll() }
}
