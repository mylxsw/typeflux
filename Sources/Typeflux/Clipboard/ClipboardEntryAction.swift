import Foundation

/// Something the user can do with a clipboard panel row.
enum ClipboardEntryAction: String, Equatable, CaseIterable {
    case paste
    /// Text: same as paste. Files: pastes their paths as text.
    case pastePlainText
    /// Text: edit in the panel, then paste; the stored entry is unchanged.
    case editBeforePaste
    case saveSnippet
    case editSnippet
    case copy
    /// Uploaded screenshots: copy the link in another format, copy the image itself, open the link.
    case copyAsURL
    case copyAsMarkdown
    case copyAsHTML
    case copyImage
    case openLink
    case quickLook
    case revealInFinder
    case saveToDownloads
    case copyImageText
    /// Images: open in the screenshot editor.
    case editImage
    /// Images: join the ⌘-clicked images (or this one's) in the stitch panel.
    case stitchImages
    case retryTranscription
    /// Filters the panel to entries copied from the same app.
    case showOnlyApp
    case togglePin
    case delete
    /// Deletes every unpinned entry copied from the same app, after confirming.
    case deleteAllFromApp

    /// Actions that need the entry's files to still exist.
    var requiresContent: Bool {
        switch self {
        case .paste, .pastePlainText, .copy, .quickLook, .revealInFinder, .saveToDownloads, .copyImageText,
             .copyImage, .editImage, .stitchImages: true
        case .copyAsURL, .copyAsMarkdown, .copyAsHTML, .openLink: false
        case .saveSnippet, .editSnippet, .editBeforePaste, .retryTranscription, .showOnlyApp,
             .togglePin, .delete, .deleteAllFromApp: false
        }
    }

    /// The actions offered for an entry, in menu order.
    static func available(for entry: ClipboardEntry) -> [ClipboardEntryAction] {
        var actions: [ClipboardEntryAction] = [.paste]
        if entry.kind.isTextual || !entry.filePaths.isEmpty || entry.upload != nil {
            actions.append(.pastePlainText)
        }
        if entry.kind.isTextual, entry.text != nil {
            actions.append(.editBeforePaste)
        }
        actions.append(.copy)
        if entry.upload != nil {
            actions += [.copyAsURL, .copyAsMarkdown, .copyAsHTML, .copyImage, .openLink]
        }
        actions += contentActions(for: entry)
        if entry.kind.isTextual, entry.text != nil {
            actions.append(entry.snippet == nil ? .saveSnippet : .editSnippet)
        }
        let fromApp = ClipboardAppFilter(entry: entry) != nil
        if fromApp {
            actions.append(.showOnlyApp)
        }
        if entry.snippet == nil { actions.append(.togglePin) }
        actions.append(.delete)
        if fromApp, entry.snippet == nil {
            actions.append(.deleteAllFromApp)
        }
        return actions
    }

    /// Previews and file actions, between copying and pinning.
    private static func contentActions(for entry: ClipboardEntry) -> [ClipboardEntryAction] {
        var actions: [ClipboardEntryAction] = []
        if !entry.kind.isTextual {
            actions.append(.quickLook)
        }
        if !entry.filePaths.isEmpty {
            actions.append(.revealInFinder)
        }
        if entry.imagePath != nil {
            actions.append(.saveToDownloads)
        }
        if entry.kind == .image {
            actions.append(.copyImageText)
        }
        if !entry.imageURLs.isEmpty {
            actions += [.editImage, .stitchImages]
        }
        if entry.kind == .voice {
            actions.append(.retryTranscription)
        }
        return actions
    }

    /// The link format an uploaded screenshot's copy action writes.
    var linkFormat: UploadLinkFormat? {
        switch self {
        case .copyAsURL: .url
        case .copyAsMarkdown: .markdown
        case .copyAsHTML: .html
        default: nil
        }
    }

    func title(for entry: ClipboardEntry) -> String {
        if entry.upload != nil {
            // Enter pastes the link; ⌘↩ the image.
            switch self {
            case .paste: return L("clipboard.action.pasteLink")
            case .pastePlainText: return L("clipboard.action.pasteImage")
            case .copy: return L("clipboard.action.copyLink")
            default: break
            }
        }
        if self == .pastePlainText, !entry.kind.isTextual { return L("clipboard.action.pastePath") }
        if self == .togglePin, entry.isPinned { return L("clipboard.action.unpin") }
        if self == .showOnlyApp || self == .deleteAllFromApp {
            return L(titleKey, entry.sourceAppName ?? entry.sourceBundleID ?? "")
        }
        return L(titleKey)
    }

    private var titleKey: String {
        switch self {
        case .togglePin: "clipboard.action.pin"
        default: "clipboard.action.\(self)"
        }
    }

    /// The shortcut shown next to the action in the menu.
    var shortcutLabel: String? {
        switch self {
        case .paste: "↩"
        case .pastePlainText: "⌘↩"
        case .editBeforePaste, .editImage: "⌘E"
        case .stitchImages: "⌘J"
        case .copy: "⌘C"
        case .quickLook: "⌘Y"
        case .togglePin: "⌘P"
        case .delete: "⌘⌫"
        case .saveSnippet, .editSnippet, .revealInFinder, .saveToDownloads, .copyImageText, .retryTranscription,
             .showOnlyApp, .deleteAllFromApp, .copyAsURL, .copyAsMarkdown, .copyAsHTML, .copyImage, .openLink: nil
        }
    }
}
