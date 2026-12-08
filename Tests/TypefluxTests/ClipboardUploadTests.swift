import AppKit
@testable import Typeflux
import SQLite3
import XCTest

final class ClipboardUploadTests: XCTestCase {
    private var directory: URL!
    private let upload = ClipboardUpload(url: "https://img.example.com/2026/12/a1b2c3.png?X-Amz-Signature=abc",
                                         format: .markdown, hostName: "Blog", provider: .r2, expiresAt: nil)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ClipboardUploadTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testStoreKeepsTheImageAndItsLink() throws {
        let store = SQLiteClipboardHistoryStore(baseDir: directory, notificationCenter: NotificationCenter())
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let item = try XCTUnwrap(store.recordUpload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3,
                                                    upload: upload, source: ClipboardSource(bundleID: "ai.gulu", appName: "Typeflux"),
                                                    at: date))
        let second = try XCTUnwrap(store.recordUpload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3,
                                                      upload: ClipboardUpload(url: "https://x/2.png", format: .url,
                                                                              hostName: "B", provider: .s3),
                                                      source: nil, at: date.addingTimeInterval(1)))
        let items = store.items(limit: 10)
        XCTAssertEqual(items.count, 2, "each upload is its own entry")
        let stored = try XCTUnwrap(items.first { $0.id == item.id })
        XCTAssertEqual(stored.upload, upload)
        XCTAssertEqual(stored.payload, .image)
        XCTAssertEqual(stored.imagePixelWidth, 4)
        XCTAssertEqual(stored.text, upload.text)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(stored.imagePath))), ImageHostFixtures.png)
        XCTAssertEqual(items.first?.id, second.id)

        store.delete(id: item.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.imagePath!))

        // A plain copy of the same image is a separate, ordinary entry.
        store.record(.image(png: ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3), source: nil, at: date)
        XCTAssertEqual(store.items(limit: 10).filter { $0.upload == nil }.count, 1)
    }

    func testOlderDatabasesGainTheUploadColumn() throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("clipboard.sqlite").path, &database), SQLITE_OK)
        let legacy = """
        CREATE TABLE clipboard_items (id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL, date REAL NOT NULL,
        text TEXT, file_paths TEXT, image_path TEXT, image_width INTEGER, image_height INTEGER,
        byte_size INTEGER NOT NULL DEFAULT 0, content_hash TEXT NOT NULL UNIQUE, source_bundle_id TEXT,
        source_app_name TEXT, pinned INTEGER NOT NULL DEFAULT 0, snippet_name TEXT, snippet_alias TEXT,
        snippet_alias_key TEXT);
        INSERT INTO clipboard_items (id, payload, date, text, content_hash) VALUES
        ('\(UUID().uuidString)', 'text', 1, 'old', 'h1');
        """
        XCTAssertEqual(sqlite3_exec(database, legacy, nil, nil, nil), SQLITE_OK)
        sqlite3_close(database)

        let store = SQLiteClipboardHistoryStore(baseDir: directory, notificationCenter: NotificationCenter())
        XCTAssertEqual(store.items(limit: 10).map(\.text), ["old"])
        XCTAssertNil(store.items(limit: 10).first?.upload)
        XCTAssertNotNil(store.recordUpload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, upload: upload,
                                           source: nil, at: Date()))
        XCTAssertEqual(store.items(limit: 10).count, 2)
    }

    func testMonitorRespectsTheCapturePolicy() {
        let store = InMemoryClipboardHistoryStore()
        var policy = ClipboardCapturePolicy.default
        let monitor = ClipboardMonitor(pasteboard: StubPasteboard(), store: store, isEnabled: { true },
                                       policy: { policy })
        let source = ClipboardSource(bundleID: "ai.gulu.app.typeflux", appName: "Typeflux")
        XCTAssertEqual(monitor.recordUpload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, upload: upload,
                                            source: source)?.upload, upload)
        policy.plainTextOnly = true
        let textOnly = monitor.recordUpload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, upload: upload,
                                            source: source)
        XCTAssertEqual(textOnly?.payload, .text)
        XCTAssertEqual(textOnly?.text, upload.text)
        policy.plainTextOnly = false
        policy.ignoredBundleIDs = ["ai.gulu.app.typeflux"]
        XCTAssertNil(monitor.recordUpload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, upload: upload,
                                          source: source))
        let disabled = ClipboardMonitor(pasteboard: StubPasteboard(), store: store, isEnabled: { false })
        XCTAssertNil(disabled.recordUpload(ImageHostFixtures.png, pixelWidth: 4, pixelHeight: 3, upload: upload,
                                           source: source))
    }

    func testMarkedLinksAreNotCapturedAgain() {
        XCTAssertTrue(ClipboardCaptureRules.shouldIgnore(types: [UploadedLinkPasteboard.markerType, "public.utf8-plain-text"]))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipboardUploadTests-\(UUID())"))
        UploadedLinkPasteboard.write("![](https://x/a.png)", to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "![](https://x/a.png)")
        XCTAssertTrue(pasteboard.types?.contains(NSPasteboard.PasteboardType(UploadedLinkPasteboard.markerType)) == true)
        pasteboard.releaseGlobally()
    }

    // MARK: Panel

    private func entry() -> ClipboardEntry {
        let item = ClipboardItem(id: UUID(), payload: .image, date: Date(), text: upload.text, filePaths: [],
                                 imagePath: "/tmp/a.png", imagePixelWidth: 1400, imagePixelHeight: 1116,
                                 byteSize: 842_000, contentHash: "u", sourceBundleID: "ai.gulu", sourceAppName: "Typeflux",
                                 isPinned: false, upload: upload)
        return ClipboardFeed.entry(for: item)
    }

    func testFeedShowsUploadsUnderTheirOwnTab() {
        let uploaded = entry()
        XCTAssertEqual(uploaded.kind, .image)
        XCTAssertEqual(uploaded.upload, upload)
        XCTAssertEqual(uploaded.mediaCaption, "img.example.com/2026/12/a1b2c3.png")
        XCTAssertEqual(uploaded.title, upload.text)
        let plain = ClipboardFeed.entry(for: ClipboardItem(
            id: UUID(), payload: .text, date: Date(), text: "hello", filePaths: [], imagePath: nil,
            imagePixelWidth: nil, imagePixelHeight: nil, byteSize: 5, contentHash: "t", sourceBundleID: nil,
            sourceAppName: nil, isPinned: false, upload: upload
        ))
        XCTAssertNil(plain.upload, "only image entries carry an upload")
        XCTAssertEqual(ClipboardFeed.filter([uploaded, plain], category: .uploaded, query: "").map(\.id), [uploaded.id])
        XCTAssertEqual(ClipboardFeed.filter([uploaded, plain], category: .screenshot, query: "").map(\.id), [uploaded.id])
        XCTAssertEqual(ClipboardFeed.filter([uploaded], category: .uploaded, query: "blog").count, 1)
        XCTAssertEqual(ClipboardFeed.filter([uploaded], category: .uploaded, query: "a1b2c3").count, 1)
        XCTAssertEqual(ClipboardFeed.filter([uploaded], category: .all, query: "Cloudflare").count, 1)
        XCTAssertEqual(ClipboardCategory.uploaded.searchPlaceholderKey, "clipboard.uploaded.search")
        XCTAssertEqual(ClipboardCategory.uploaded.emptyKey, "clipboard.uploaded.empty")
    }

    func testUploadedEntriesOfferLinkActions() {
        let uploaded = entry()
        let actions = ClipboardEntryAction.available(for: uploaded)
        XCTAssertEqual(Array(actions.prefix(8)),
                       [.paste, .pastePlainText, .copy, .copyAsURL, .copyAsMarkdown, .copyAsHTML, .copyImage, .openLink])
        XCTAssertTrue(actions.contains(.togglePin))
        XCTAssertTrue(actions.contains(.delete))
        XCTAssertEqual(ClipboardEntryAction.copyAsHTML.linkFormat, .html)
        XCTAssertNil(ClipboardEntryAction.paste.linkFormat)
        XCTAssertFalse(ClipboardEntryAction.openLink.requiresContent)
        XCTAssertTrue(ClipboardEntryAction.copyImage.requiresContent)
        XCTAssertNil(ClipboardEntryAction.openLink.shortcutLabel)
        XCTAssertTrue(ClipboardPanelRow.startsMenuGroup(.copyAsURL, after: .copy))
        XCTAssertTrue(ClipboardPanelRow.startsMenuGroup(.quickLook, after: .openLink))
    }

    func testUploadedEntryDetails() {
        let uploaded = entry()
        let details = ClipboardEntryFormatter.details(for: uploaded, now: uploaded.date)
        XCTAssertEqual(details.first, UploadLinkFormat.markdown.title)
        XCTAssertTrue(details.contains("1400×1116"))
        XCTAssertTrue(details.contains("Blog"))
        XCTAssertFalse(details.contains("Typeflux"))
        XCTAssertEqual(details.count, 4, "format, size, host and time; no byte count")
        XCTAssertEqual(upload.text(in: .url), upload.url)
        XCTAssertEqual(ClipboardUpload(url: "s3.example.com/a.png?x=1#f", format: .url, hostName: "", provider: .s3)
            .shortURL, "s3.example.com/a.png")
    }
}

private final class StubPasteboard: PasteboardReading {
    var changeCount: Int { 0 }
    func readContents() -> PasteboardContents { PasteboardContents() }
}
