import Foundation

/// A clipboard payload persisted by `ClipboardHistoryStore`.
struct ClipboardItem: Identifiable, Equatable {
    enum Payload: String {
        case text
        case image
        case files
    }

    let id: UUID
    var payload: Payload
    /// The last time this content was copied. Copying it again moves it to the top.
    var date: Date
    var text: String?
    var filePaths: [String]
    /// Absolute path of the stored PNG for image payloads.
    var imagePath: String?
    var imagePixelWidth: Int?
    var imagePixelHeight: Int?
    var byteSize: Int64
    var contentHash: String
    var sourceBundleID: String?
    var sourceAppName: String?
    var isPinned: Bool
    var snippet: ClipboardSnippet?
    /// Set on a screenshot uploaded to an image host: the image plus the link it got.
    var upload: ClipboardUpload?
}

/// Where an uploaded screenshot ended up. Pasting the entry pastes `text`, the link in the format it
/// was copied in.
struct ClipboardUpload: Codable, Equatable, Sendable {
    var url: String
    var format: UploadLinkFormat
    var hostName: String
    var provider: ImageHostProvider
    /// When a presigned link stops working; nil for public links.
    var expiresAt: Date?

    var text: String { format.text(for: url) }

    func text(in format: UploadLinkFormat) -> String { format.text(for: url) }

    /// The link without its scheme or signature, for captions: "img.example.com/2026/12/a1b2c3.png".
    var shortURL: String {
        guard var components = URLComponents(string: url) else { return url }
        components.query = nil
        components.fragment = nil
        let text = components.string ?? url
        return text.replacingOccurrences(of: "^[a-zA-Z]+://", with: "", options: .regularExpression)
    }
}
