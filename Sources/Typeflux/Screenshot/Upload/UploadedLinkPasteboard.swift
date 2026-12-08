import AppKit

/// Writes an uploaded screenshot's link to the pasteboard with a private marker type, so clipboard
/// history skips it: the upload is recorded once, as an uploaded image entry, not also as a link.
enum UploadedLinkPasteboard {
    static let markerType = "ai.gulu.app.typeflux.uploaded-link"

    static func write(_ text: String) {
        write(text, to: .general)
    }

    static func write(_ text: String, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, NSPasteboard.PasteboardType(markerType)], owner: nil)
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(markerType))
    }
}

/// The width and height a PNG declares in its header, without decoding it.
struct PNGPixelSize: Equatable {
    let width: Int
    let height: Int

    init?(_ png: Data) {
        let bytes = [UInt8](png.prefix(24))
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard bytes.count == 24, Array(bytes[0 ..< 8]) == signature,
              Array(bytes[12 ..< 16]) == Array("IHDR".utf8) else { return nil }
        func int(_ offset: Int) -> Int {
            bytes[offset ..< offset + 4].reduce(0) { $0 << 8 | Int($1) }
        }
        width = int(16)
        height = int(20)
    }
}
