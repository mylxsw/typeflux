@testable import Typeflux
import XCTest

/// Editing and stitching images from the clipboard panel, and the files the screenshot editor writes.
final class ClipboardImageStitchTests: XCTestCase {
    private var model: ClipboardPanelModel!
    private var performed: [(ClipboardEntryAction, String?)] = []
    private var stitched: [[URL]] = []

    override func setUp() {
        super.setUp()
        performed = []
        stitched = []
        model = ClipboardPanelModel()
        model.onAction = { [unowned self] action, entry in performed.append((action, entry.imagePath)) }
        model.onStitch = { [unowned self] urls in stitched.append(urls) }
        model.fileExists = { _ in true }
    }

    private let entries = [
        ClipboardTestSupport.entry(.image, imagePath: "/tmp/a.png"),
        ClipboardTestSupport.entry(.text, text: "words"),
        ClipboardTestSupport.entry(.image, imagePath: "/tmp/b.png"),
        ClipboardTestSupport.entry(.images, filePaths: ["/tmp/c.jpg", "/tmp/notes.txt", "/tmp/d.heic"])
    ]

    func testImageURLsAndActions() {
        XCTAssertEqual(entries[0].imageURLs, [URL(fileURLWithPath: "/tmp/a.png")])
        XCTAssertEqual(entries[1].imageURLs, [])
        XCTAssertEqual(entries[3].imageURLs.map(\.lastPathComponent), ["c.jpg", "d.heic"])
        XCTAssertTrue(ClipboardEntryAction.available(for: entries[0]).contains(.stitchImages))
        XCTAssertTrue(ClipboardEntryAction.available(for: entries[3]).contains(.editImage))
        XCTAssertFalse(ClipboardEntryAction.available(for: entries[1]).contains(.editImage))
        XCTAssertTrue(ClipboardEntryAction.editImage.requiresContent)
        XCTAssertTrue(ClipboardEntryAction.stitchImages.requiresContent)
    }

    func testCommandEOpensImagesInTheEditorAndCommandJStitches() {
        let command = ClipboardPanelKeyCommand.command(keyCode: 38, modifiers: .command, characters: "j",
                                                       queryIsEmpty: true, hasTextSelection: false)
        XCTAssertEqual(command, .action(.stitchImages))
        model.reset(entries: entries)
        model.perform(.editBeforePaste, at: 0)
        XCTAssertEqual(performed.last?.0, .editImage)
        model.perform(.stitchImages, at: 2)
        XCTAssertEqual(performed.last?.0, .stitchImages)
        XCTAssertEqual(performed.last?.1, "/tmp/b.png")
        XCTAssertTrue(stitched.isEmpty)
        // Text keeps ⌘E for editing before pasting, which stays in the panel.
        model.perform(.editBeforePaste, at: 1)
        XCTAssertEqual(model.editingText, "words")
        XCTAssertEqual(performed.count, 2)
    }

    func testCommandClickPicksImagesInOrder() {
        model.reset(entries: entries)
        model.toggleStitch(at: 2)
        model.toggleStitch(at: 1)
        model.toggleStitch(at: 3)
        model.toggleStitch(at: 0)
        model.toggleStitch(at: 9)
        XCTAssertEqual(model.stitchOrder(of: entries[2]), 1)
        XCTAssertNil(model.stitchOrder(of: entries[1]))
        XCTAssertEqual(model.stitchOrder(of: entries[0]), 3)
        model.toggleStitch(at: 3)
        XCTAssertEqual(model.stitchOrder(of: entries[0]), 2)
        XCTAssertEqual(model.stitchURLs.map(\.lastPathComponent), ["b.png", "a.png"])

        model.perform(.stitchImages, at: 1)
        XCTAssertEqual(stitched.last?.map(\.lastPathComponent), ["b.png", "a.png"])
        XCTAssertTrue(model.stitchSelection.isEmpty)
        XCTAssertTrue(performed.isEmpty)

        model.toggleStitch(at: 0)
        model.clearStitchSelection()
        XCTAssertNil(model.stitchOrder(of: entries[0]))
        model.toggleStitch(at: 0)
        model.reset(entries: entries)
        XCTAssertTrue(model.stitchSelection.isEmpty)
    }

    func testEscapeDropsThePickBeforeClosingThePanel() {
        var dismissed = 0
        model.onDismiss = { dismissed += 1 }
        model.reset(entries: entries)
        model.toggleStitch(at: 0)
        model.toggleStitch(at: 2)
        model.cancel()
        XCTAssertTrue(model.stitchSelection.isEmpty)
        XCTAssertEqual(dismissed, 0, "The first escape only drops the pick")
        model.cancel()
        XCTAssertEqual(dismissed, 1)
    }

    func testThePickIsCappedAndSkipsMissingFiles() {
        let many = (0 ..< ScreenshotStitchModel.maxItems + 2).map {
            ClipboardTestSupport.entry(.image, imagePath: "/tmp/\($0).png")
        }
        model.fileExists = { $0 != "/tmp/0.png" }
        model.reset(entries: many)
        for index in many.indices { model.toggleStitch(at: index) }
        XCTAssertNil(model.stitchOrder(of: many[0]))
        XCTAssertEqual(model.stitchSelection.count, ScreenshotStitchModel.maxItems)
        model.onStitch = nil
        XCTAssertFalse(model.stitchPicked(fallback: nil))
        XCTAssertEqual(model.stitchSelection.count, ScreenshotStitchModel.maxItems)
        model.clearStitchSelection()
        model.onStitch = { [unowned self] in stitched.append($0) }
        XCTAssertTrue(model.stitchPicked(fallback: many[1]))
        XCTAssertEqual(stitched.last, [URL(fileURLWithPath: "/tmp/1.png")])
        XCTAssertFalse(model.stitchPicked(fallback: nil))
    }

    // MARK: Files

    func testSavingACopyNeverOverwrites() throws {
        let directory = ClipboardTestSupport.temporaryDirectory("ScreenshotCopy")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("shot.jpg")
        try Data("original".utf8).write(to: original)
        let first = try ScreenshotOutput.saveCopy(Data("a".utf8), nextTo: original, fileManager: .default)
        let second = try ScreenshotOutput.saveCopy(Data("b".utf8), nextTo: original, fileManager: .default)
        let name = L("screenshot.edit.copyName", "shot")
        XCTAssertEqual(first.lastPathComponent, "\(name).png")
        XCTAssertEqual(second.lastPathComponent, "\(name) (2).png")
        XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: second), Data("b".utf8))
    }

    /// Moves "trashed" files into a folder of its own instead of the user's Trash.
    private final class LocalTrash: FileManager {
        let bin: URL
        init(bin: URL) { self.bin = bin }
        override func trashItem(at url: URL, resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?)
            throws {
            let destination = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try moveItem(at: url, to: destination)
            outResultingURL?.pointee = destination as NSURL
        }
    }

    func testReplacingMovesTheOriginalToTheTrashFirst() throws {
        let directory = ClipboardTestSupport.temporaryDirectory("ScreenshotReplace")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let bin = directory.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let original = directory.appendingPathComponent("shot.png")
        try Data("original".utf8).write(to: original)
        try ScreenshotOutput.replace(original, with: Data("edited".utf8), fileManager: LocalTrash(bin: bin))
        XCTAssertEqual(try Data(contentsOf: original), Data("edited".utf8))
        let trashed = try FileManager.default.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil)
        XCTAssertEqual(trashed.map { try? Data(contentsOf: $0) }, [Data("original".utf8)])
    }

    func testReplacingAMissingFileFailsWithoutWriting() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).png")
        XCTAssertThrowsError(try ScreenshotOutput.replace(missing, with: Data("x".utf8), fileManager: .default))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    @MainActor
    func testSavedNoticesOfferEditing() {
        let url = URL(fileURLWithPath: "/tmp/Desktop/shot.png")
        XCTAssertEqual(ScreenshotToastController.content(for: .saved(url)).editURL, url)
        XCTAssertNil(ScreenshotToastController.content(for: .replaced(url)).editURL)
        XCTAssertEqual(ScreenshotToastController.content(for: .replaced(url)).revealURL, url)
        XCTAssertTrue(ScreenshotToastController.content(for: .imageUnreadable).isError)
        XCTAssertTrue(ScreenshotToastController.content(for: .imageTooLarge).isError)
        XCTAssertTrue(ScreenshotToastController.content(for: .stitchFull).message
            .contains("\(ScreenshotStitchModel.maxItems)"))
    }
}
