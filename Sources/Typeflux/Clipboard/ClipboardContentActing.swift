import Foundation
import TypefluxMediaProtocol

/// System side effects of clipboard panel actions on non-text entries.
protocol ClipboardContentActing: AnyObject {
    var pasteboardRevision: Int? { get }
    /// Puts the entry's files or image on the general pasteboard; `asPlainText` writes file paths.
    @discardableResult
    func writeToPasteboard(_ entry: ClipboardEntry, asPlainText: Bool, image: AskWorkflowImage.Clipboard?) -> Bool
    func prepareImage(_ entry: ClipboardEntry) async throws -> AskWorkflowImage.Clipboard?
    @MainActor func imagePreparation(for entry: ClipboardEntry) -> ClipboardImagePreparation
    /// Sends ⌘V to the frontmost app.
    func sendPasteShortcut()
    func revealInFinder(_ urls: [URL])
    /// Copies a stored image into ~/Downloads and returns the new file.
    func saveToDownloads(_ url: URL) -> URL?
    func recognizeText(in imageURL: URL) async throws -> String?
    /// Binds read-only preparation at the explicit action, before its task is queued.
    @MainActor func textRecognition(in imageURL: URL) -> ClipboardTextRecognition
}


extension ClipboardContentActing {
    var pasteboardRevision: Int? { nil }
    @MainActor func imagePreparation(for entry: ClipboardEntry) -> ClipboardImagePreparation {
        .init(prepare: { try await self.prepareImage(entry) })
    }
    @MainActor func textRecognition(in imageURL: URL) -> ClipboardTextRecognition {
        .init(recognize: { try await self.recognizeText(in: imageURL) })
    }
    func prepareImage(_ entry: ClipboardEntry) async throws -> AskWorkflowImage.Clipboard? {
        guard entry.filePaths.isEmpty, let path = entry.imagePath else { return nil }
        return try await AskWorkflowImage.clipboard(URL(fileURLWithPath: path), preserveOriginalPNG: true)
    }
}

/// Binds native availability at the explicit copy request, independently of copy permission.
@MainActor struct ClipboardImagePreparation {
    let prepare: () async throws -> AskWorkflowImage.Clipboard?
    var isCurrent: () -> Bool = { true }

    static func make(for entry: ClipboardEntry, worker: MediaWorker, storedImageDirectory: URL? = nil,
                     readSource: @escaping @Sendable (URL) throws -> Data = { try AskWorkflowImage.read($0) }) -> Self {
        guard entry.filePaths.isEmpty, let path = entry.imagePath else { return .init(prepare: { nil }) }
        let authorization = worker.authorization(), url = URL(fileURLWithPath: path)
        if !worker.permits(authorization), let storedImageDirectory, case let .clipboard(id) = entry.origin {
            let name = id.uuidString + ".png"
            if url.standardizedFileURL.path == storedImageDirectory.appendingPathComponent(name).standardizedFileURL.path {
                return .init(prepare: {
                    try await AskWorkflowImage.work(reportBusy: true) { _ in
                        let revision = try ClipboardImageRevision(url)
                        let root = try AskSecureDirectory.openRoot(storedImageDirectory, create: false, privateRoot: false)
                        let png = try root.readFile(name, limit: ClipboardCaptureRules.maximumImageBytes)
                        guard png.count == entry.byteSize, png.starts(with: [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]),
                              revision.matches(url) else { throw MediaFailure.unreadable }
                        let reservation = try AskToolPixelBudget.shared.acquire(bytes: png.count)
                        return .init(png: png, tiff: nil, reservation: reservation, sourceRevision: revision)
                    }
                })
            }
        }
        return .init(prepare: {
            try await AskWorkflowImage.clipboard(url, worker: worker, preserveOriginalPNG: true,
                authorization: authorization, readSource: readSource)
        }, isCurrent: { worker.permits(authorization) })
    }
}

/// Native availability is retained separately from the caller's permission to copy.
/// Independent custom actions/recognizers keep their own lifecycle contract.
@MainActor struct ClipboardTextRecognition {
    let recognize: () async throws -> String?
    var isCurrent: () -> Bool = { true }

    static func make(in url: URL, worker: MediaWorker,
                     textRecognizer: (any ImageTextRecognizing)? = nil) -> Self {
        // Production injects this native facade; arbitrary custom/actor owners stay independent.
        if let native = textRecognizer as? VisionImageTextRecognizer {
            let authorization = native.worker.authorization()
            return .init(recognize: {
                try await native.recognizeText(in: .url(url), authorization: authorization).string
            }, isCurrent: { native.worker.permits(authorization) })
        }
        if let textRecognizer {
            return .init(recognize: { try await textRecognizer.recognizeText(in: .url(url)).string })
        }
        let authorization = worker.authorization()
        let recognizer = ClipboardTextRecognizer(worker: worker)
        return .init(recognize: { try await recognizer.recognize(url, authorization: authorization) },
                     isCurrent: { worker.permits(authorization) })
    }
}
