import AppKit
import Testing
@testable import Typeflux

/// Choosing the images to stitch: the list, the order they are picked in and what is handed to the strip.
@Suite("Screenshot stitch picker", .serialized, .exclusiveUIState)
@MainActor
struct ScreenshotStitchPickerTests {
    /// 14:50 on a Sunday, away from any day boundary.
    nonisolated static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 14, minute: 50))!

    final class Folder {
        let url = ClipboardTestSupport.temporaryDirectory("StitchPicker")
        deinit { try? FileManager.default.removeItem(at: url) }

        func image(_ name: String, width: Int = 60, height: Int = 40) throws -> URL {
            let file = url.appendingPathComponent(name)
            try ScreenshotImageExporter.png(ScreenCaptureTestSupport.image(width: width, height: height), scale: 2)
                .write(to: file)
            return file
        }
    }

    nonisolated static func entry(_ url: URL, minutesAgo: Double = 0, app: String? = "Safari", files: Bool = false,
                      size: CGSize? = CGSize(width: 60, height: 40), now: Date = now) -> ClipboardEntry {
        ClipboardEntry(origin: .clipboard(UUID()), kind: .image, date: now.addingTimeInterval(-minutesAgo * 60),
                       text: nil, filePaths: files ? [url.path] : [], imagePath: files ? nil : url.path,
                       imagePixelSize: size, byteSize: 0, sourceBundleID: nil, sourceAppName: app, isPinned: false)
    }

    private func picker(_ entries: [ClipboardEntry]) async -> ScreenshotStitchPicker {
        let picker = ScreenshotStitchPicker(clipboardEntries: { entries })
        picker.begin(items: [])
        await picker.settle()
        return picker
    }

    @Test func `copied images are listed newest first and once`() async throws {
        let folder = Folder()
        let first = try folder.image("a.png"), second = try folder.image("b.png")
        let missing = folder.url.appendingPathComponent("gone.png")
        let picker = await picker([Self.entry(first, minutesAgo: 9), Self.entry(second, minutesAgo: 1, size: nil),
                                   Self.entry(first, minutesAgo: 20), Self.entry(missing)])
        #expect(picker.candidates.map(\.url) == [second, first])
        #expect(picker.candidates[0].entry.imagePixelSize == CGSize(width: 60, height: 40), "Read from the file")
        #expect(picker.highlighted == picker.candidates[0].id)
        #expect(!picker.isLoading && picker.picked.isEmpty && !picker.hasStrip)
    }

    @Test func `rows are grouped by day`() {
        let url = URL(fileURLWithPath: "/tmp/a.png")
        let candidates = [0, 10, 24 * 60, 5 * 24 * 60].map { minutes in
            ScreenshotStitchPicker.Candidate(id: "\(minutes)", url: url,
                                             entry: Self.entry(url, minutesAgo: Double(minutes)))
        }
        let rows = ScreenshotStitchPicker.rows(candidates, now: Self.now)
        #expect(rows.map(\.header) == [L("clipboard.section.today"), nil, L("clipboard.section.yesterday"),
                                       L("clipboard.section.earlier")])
    }

    @Test func `the numbers follow the order of picking`() async throws {
        let folder = Folder()
        let urls = try (0 ..< 3).map { try folder.image("\($0).png") }
        let picker = await picker(urls.enumerated().map { Self.entry($1, minutesAgo: Double($0)) })
        let ids = picker.candidates.map(\.id)
        #expect(picker.toggle(ids[2]) && picker.toggle(ids[0]) && picker.toggle(ids[1]))
        #expect(ids.map(picker.order(of:)) == [2, 3, 1])
        picker.toggle(ids[2])
        #expect(ids.map(picker.order(of:)) == [1, 2, nil])
        #expect(!picker.toggle("unknown"))

        picker.moveHighlight(by: 1)
        #expect(picker.highlighted == ids[1])
        picker.moveHighlight(by: 5)
        #expect(picker.highlighted == ids[2], "Stops at the last row")
        picker.highlight("unknown")
        #expect(picker.highlighted == ids[2])
        picker.highlight(ids[0])
        #expect(picker.current?.id == ids[0])
    }

    @Test func `files and captures are picked and shown first`() async throws {
        let folder = Folder()
        let copied = try folder.image("copied.png"), added = try folder.image("added.png")
        let text = folder.url.appendingPathComponent("broken.png")
        try Data("no image".utf8).write(to: text)
        let picker = await picker([Self.entry(copied)])
        var result: (Int, Int)?
        picker.add([added, text, copied]) { result = ($0, $1) }
        await picker.settle()
        #expect(result?.0 == 1 && result?.1 == 0)
        #expect(picker.candidates.map(\.url) == [added, copied], "A copied file is not listed twice")
        #expect(picker.picked == picker.candidates.map(\.id))
        #expect(picker.highlighted == picker.candidates[0].id)

        let capture = ScreenshotLoadedImage(image: ScreenCaptureTestSupport.image(width: 30, height: 30), scale: 2)
        #expect(picker.add([capture]) == 1)
        #expect(picker.picked.count == 3 && picker.current?.url == nil)
        let slots = picker.slots()
        #expect(slots.count == 3)
        for slot in slots {
            guard case let .load(load) = slot else { Issue.record("Nothing is in the strip yet"); continue }
            #expect(load() != nil)
        }
    }

    @Test func `no more than the limit can be picked`() async {
        let picker = await picker([])
        let image = ScreenshotLoadedImage(image: ScreenCaptureTestSupport.image(width: 10, height: 10), scale: 1)
        let limit = ScreenshotStitchModel.maxItems
        #expect(picker.add(Array(repeating: image, count: limit + 2)) == limit)
        #expect(picker.isFull && picker.candidates.count == limit + 2)
        let outside = picker.candidates.first { picker.order(of: $0.id) == nil }
        #expect(!picker.toggle(outside?.id ?? ""))
    }

    @Test func `picking again starts from the strip`() async throws {
        let folder = Folder()
        let url = try folder.image("copied.png")
        let image = ScreenCaptureTestSupport.image(width: 60, height: 40)
        let items = [ScreenshotStitchModel.Item.make(.init(image: image, scale: 2, url: nil)),
                     .make(.init(image: image, scale: 2, url: url)), .make(.init(image: image, scale: 2, url: url))]
        let picker = ScreenshotStitchPicker(clipboardEntries: { [Self.entry(url)] })
        picker.begin(items: items)
        #expect(picker.hasStrip && picker.picked.count == 3)
        await picker.settle()
        #expect(picker.candidates.count == 3, "The copied image is the one already in the strip")
        let ids = picker.slots().map { slot in if case let .item(id) = slot { id } else { UUID?.none } }
        #expect(ids == items.map(\.id))
        picker.end()
        #expect(!picker.isActive && picker.rows.isEmpty && picker.slots().isEmpty)
        #expect(picker.add([.init(image: image, scale: 2)]) == 0, "Nothing is added while not picking")
    }

    @Test func `a picked image stays when its record is cleared`() async throws {
        let folder = Folder()
        let kept = try folder.image("kept.png"), dropped = try folder.image("dropped.png")
        let entries = [Self.entry(kept), Self.entry(dropped)]
        let source = EntrySource(entries)
        let picker = ScreenshotStitchPicker(clipboardEntries: { source.entries })
        picker.begin(items: [])
        await picker.settle()
        picker.toggle(ScreenshotStitchPicker.id(for: kept))
        source.entries = []
        picker.reload()
        await picker.settle()
        #expect(picker.candidates.map(\.url) == [kept])
        #expect(picker.picked.count == 1)
    }

    private final class EntrySource: @unchecked Sendable {
        var entries: [ClipboardEntry]
        init(_ entries: [ClipboardEntry]) { self.entries = entries }
    }

    @Test func `thumbnails and large images come from the file or memory`() async throws {
        let folder = Folder()
        let url = try folder.image("long.png", width: 400, height: 3000)
        let picker = await picker([Self.entry(url, size: CGSize(width: 400, height: 3000))])
        let candidate = try #require(picker.current)
        #expect(picker.cachedThumbnail(of: candidate) == nil)
        let thumbnail = try #require(await picker.thumbnail(of: candidate))
        #expect(thumbnail.height < 3000 && picker.cachedThumbnail(of: candidate) === thumbnail)
        let pixels = try #require(picker.pixels(of: candidate))
        #expect(await ScreenshotStitchPicker.largeImage(pixels)?.height == 3000)

        picker.add([.init(image: ScreenCaptureTestSupport.image(width: 900, height: 600), scale: 2)])
        let capture = try #require(picker.current)
        #expect(await picker.thumbnail(of: capture) != nil)
        guard case .memory = picker.pixels(of: capture) else { Issue.record("A capture has no file"); return }
        #expect(ScreenshotStitchPicker.previewSide(for: nil) == 2400)
        #expect(ScreenshotStitchPicker.previewSide(for: CGSize(width: 6000, height: 4000)) == 2400)
        #expect(ScreenshotStitchPicker.previewSide(for: CGSize(width: 1000, height: 9000)) == 9000)
    }

    @Test func `the texts describe an image like the clipboard panel`() async throws {
        let previous = AppLocalization.shared.language
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        defer { AppLocalization.shared.setLanguage(previous) }
        let url = URL(fileURLWithPath: "/tmp/photo.jpg")
        func copied(_ minutes: Double, app: String? = "微信") -> ScreenshotStitchPicker.Candidate {
            .init(id: "a", url: url, entry: Self.entry(url, minutesAgo: minutes, app: app, files: false,
                                                      size: CGSize(width: 1170, height: 2532)))
        }
        let details = ScreenshotStitchPicker.details(of: copied(18), now: Self.now)
        #expect(details.prefix(2) == ["PNG · 1170×2532", "微信"] && details[2].contains("32"))
        #expect(ScreenshotStitchPicker.details(of: copied(0, app: nil), now: Self.now).count == 2)
        #expect(ScreenshotStitchPicker.time(Self.now.addingTimeInterval(-5 * 86400), now: Self.now).contains("15"))
        #expect(ScreenshotStitchPicker.caption(of: copied(18), now: Self.now) == "微信 · \(details[2])")
        #expect(ScreenshotStitchPicker.summary(of: copied(18), now: Self.now) == "PNG · 1170×2532 · 今天 \(details[2])")
        let earlier = ScreenshotStitchPicker.summary(of: copied(5 * 1440), now: Self.now)
        #expect(earlier.contains("15") && !earlier.contains("更早"), "Before yesterday the date says when")
        let added = ScreenshotStitchPicker.Candidate(id: "b", url: url, entry: Self.entry(url, app: nil, files: true),
                                                     isCopied: false)
        #expect(ScreenshotStitchPicker.details(of: added).last == "photo.jpg")
        #expect(ScreenshotStitchPicker.caption(of: added) == "photo.jpg")
        #expect(ScreenshotStitchPicker.summary(of: added) == ScreenshotStitchPicker.kind(of: added))
    }

    @Test func `a long image is shown at reading width and others whole`() {
        typealias Large = ScreenshotStitchLargeImage
        let area = CGSize(width: 820, height: 560)
        let whole = Large.layout(CGSize(width: 1640, height: 900), in: area)
        #expect(whole.scrolls.isEmpty && whole.size == CGSize(width: 820, height: 450))
        let phone = CGSize(width: 1170, height: 2532)
        #expect(Large.layout(phone, in: area).scrolls.isEmpty, "A phone screenshot is shown whole")
        let close = Large.layout(phone, in: area, fit: .quickLook)
        #expect(close.scrolls == .vertical && close.size.width == 720, "The quick look shows it close up")
        let long = Large.layout(CGSize(width: 1170, height: 6000), in: area)
        #expect(long.scrolls == .vertical && long.size.width == 600 && long.size.height > 3000)
        #expect(Large.layout(CGSize(width: 8000, height: 400), in: area).scrolls == .horizontal)
        #expect(Large.layout(CGSize(width: 100, height: 300), in: area).size
            == CGSize(width: 100, height: 300), "Never enlarged")
        #expect(Large.layout(.zero, in: area).size == .zero)
    }
}
