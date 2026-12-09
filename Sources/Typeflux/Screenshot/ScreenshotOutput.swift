import AppKit
import Foundation

/// Where a finished screenshot goes.
protocol ScreenshotOutputting {
    /// Puts the PNG on the clipboard. It is not marked as Typeflux's own, so the
    /// clipboard history keeps it like any other copied image.
    func copy(_ png: Data) -> Bool
    /// Puts text on the clipboard, such as a color picked with the loupe.
    func copy(text: String)
    /// Writes the PNG into `directory` under a new name and returns where it went.
    func save(_ png: Data, in directory: URL, date: Date) throws -> URL
    /// Writes the PNG beside an opened file as "name edited.png" (or "(2)" and so on) and returns where it went.
    func saveCopy(_ png: Data, nextTo original: URL) throws -> URL
    /// Writes `data` where `original` is, after moving the original to the Trash.
    func replace(_ original: URL, with data: Data) throws
}

extension ScreenshotOutputting {
    func saveCopy(_ png: Data, nextTo original: URL) throws -> URL {
        try ScreenshotOutput.saveCopy(png, nextTo: original, fileManager: .default)
    }

    func replace(_ original: URL, with data: Data) throws {
        try ScreenshotOutput.replace(original, with: data, fileManager: .default)
    }
}

struct ScreenshotOutput: ScreenshotOutputting {
    var pasteboard: () -> NSPasteboard = { .general }
    var fileManager: FileManager = .default

    func copy(_ png: Data) -> Bool {
        let board = pasteboard()
        board.clearContents()
        return board.setData(png, forType: .png)
    }

    func copy(text: String) {
        let board = pasteboard()
        board.clearContents()
        board.setString(text, forType: .string)
    }

    func save(_ png: Data, in directory: URL, date: Date) throws -> URL {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = Self.availableURL(in: directory, baseName: Self.baseName(for: date)) {
            fileManager.fileExists(atPath: $0.path)
        }
        try png.write(to: url, options: .withoutOverwriting)
        return url
    }

    func saveCopy(_ png: Data, nextTo original: URL) throws -> URL {
        try Self.saveCopy(png, nextTo: original, fileManager: fileManager)
    }

    func replace(_ original: URL, with data: Data) throws {
        try Self.replace(original, with: data, fileManager: fileManager)
    }

    static func saveCopy(_ png: Data, nextTo original: URL, fileManager: FileManager) throws -> URL {
        let directory = original.deletingLastPathComponent()
        let name = original.deletingPathExtension().lastPathComponent
        let url = availableURL(in: directory, baseName: L("screenshot.edit.copyName", name)) {
            fileManager.fileExists(atPath: $0.path)
        }
        try png.write(to: url, options: .withoutOverwriting)
        return url
    }

    /// The original goes to the Trash first, so it can be put back; the new file is written only then.
    /// Should writing fail, the original is moved back where it was.
    static func replace(_ original: URL, with data: Data, fileManager: FileManager) throws {
        var trashed: NSURL?
        try fileManager.trashItem(at: original, resultingItemURL: &trashed)
        do {
            try data.write(to: original, options: .withoutOverwriting)
        } catch {
            if let trashed = trashed as URL? { try? fileManager.moveItem(at: trashed, to: original) }
            throw error
        }
    }

    /// "Typeflux Screenshot 2026-10-10 16.32.41" in the interface language.
    static func baseName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return L("screenshot.fileName", formatter.string(from: date))
    }

    /// `name.png`, or `name (2).png` and so on when that is taken.
    static func availableURL(in directory: URL, baseName: String, exists: (URL) -> Bool) -> URL {
        var url = directory.appendingPathComponent(baseName + ".png")
        var index = 2
        while exists(url) {
            url = directory.appendingPathComponent("\(baseName) (\(index)).png")
            index += 1
        }
        return url
    }
}
