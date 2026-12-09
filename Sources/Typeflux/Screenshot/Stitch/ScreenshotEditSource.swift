import Foundation
import UniformTypeIdentifiers

/// Where an image opened in the editor came from; it decides how the edits are saved and what the
/// editor's info line says.
enum ScreenshotEditSource: Equatable {
    /// A file on disk: Save writes a copy beside it, and the More menu can write over it.
    case file(URL, UTType?)
    /// A copied image from the clipboard history; it is saved like a new screenshot.
    case clipboard
    /// The stitch panel's result: ‹ and esc go back to the panel. `count` images, joined as `mode`.
    case stitch(count: Int, mode: ScreenshotStitchSettings.Mode)

    var analyticsName: String {
        switch self {
        case .file: "file"
        case .clipboard: "clipboard"
        case .stitch: "stitch"
        }
    }

    /// What the editor shows and offers for this source.
    func options(home: String = NSHomeDirectory()) -> ScreenshotLongImageOptions {
        var options = ScreenshotLongImageOptions(allowsCrop: true)
        switch self {
        case let .file(url, type):
            options.title = url.lastPathComponent
            options.detail = Self.abbreviated(url.deletingLastPathComponent().path, home: home)
            options.savesCopy = true
            options.canReplaceOriginal = type.map { type in
                ScreenshotImageLoader.writableTypes.contains { type.conforms(to: $0) }
            } ?? false
            options.canAddToStitch = true
        case .clipboard:
            options.title = L("screenshot.edit.clipboardImage")
            options.canAddToStitch = true
        case let .stitch(count, mode):
            options.title = L("screenshot.stitch.result")
            options.detail = L("screenshot.stitch.resultDetail", count, L("screenshot.stitch.mode.\(mode.rawValue)"))
            options.showsBack = true
        }
        return options
    }

    /// `~/Pictures` rather than `/Users/name/Pictures`.
    static func abbreviated(_ path: String, home: String) -> String {
        guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }
}

/// Opening image files in the screenshot process from another one (the clipboard, the launcher, Finder).
struct FeatureScreenshotOpenRequest: Codable, Sendable, Equatable {
    enum Intent: String, Codable, Sendable {
        /// One image is edited, several are stitched.
        case automatic
        case edit
        case stitch
    }

    var paths: [String]
    var intent: Intent
    /// Clipboard history files are saved like new screenshots, never beside the history's own copy.
    var fromClipboard: Bool

    init(urls: [URL], intent: Intent, fromClipboard: Bool = false) {
        paths = urls.map(\.path)
        self.intent = intent
        self.fromClipboard = fromClipboard
    }

    var urls: [URL] { paths.map { URL(fileURLWithPath: $0) } }

    static let action = "screenshotOpen"

    var command: FeatureCommand {
        .init(destination: .screenshot, action: Self.action, payload: (try? JSONEncoder().encode(self)) ?? Data())
    }
}
