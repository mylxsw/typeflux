import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// Opt-in snapshots of the production image host views: Settings, the host sheet, the editor's upload
/// button, menu and prompts, the upload toasts and uploaded clipboard entries. Written to
/// `TYPEFLUX_IMAGE_HOST_SNAPSHOTS` when it is set.
@Suite("Image host snapshots", .serialized, .exclusiveUIState)
@MainActor
struct ImageHostVisualTests {
    private static let languages: [AppLanguage] = [.simplifiedChinese, .english]
    private var keepsImages = false

    @Test mutating func renderImageHostViews() async throws {
        // Always renders, so the views are laid out and drawn in every run; keeps the images only when asked.
        let directory = ProcessInfo.processInfo.environment["TYPEFLUX_IMAGE_HOST_SNAPSHOTS"]
        keepsImages = directory != nil
        let root = directory.map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("ImageHostVisualTests-\(UUID())")
        defer { if !keepsImages { try? FileManager.default.removeItem(at: root) } }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let previousLanguage = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(previousLanguage) }
        let screenshot = Self.screenshot()
        let imageFile = root.appendingPathComponent("fixture-screenshot.png")
        try screenshot.write(to: imageFile)

        for language in Self.languages {
            AppLocalization.shared.setLanguage(language)
            let tag = language.rawValue
            try await settings(root: root, tag: tag)
            try toolbar(root: root, tag: tag)
            try toasts(root: root, tag: tag, screenshot: screenshot)
            try clipboard(root: root, tag: tag, imageFile: imageFile)
        }
        try? FileManager.default.removeItem(at: imageFile)
    }

    // MARK: Settings

    private func store(hosts: [ImageHost], defaultID: UUID?) -> ImageHostSettingsStore {
        let secrets = InMemoryImageHostSecrets()
        let store = ImageHostSettingsStore(defaults: ImageHostFixtures.defaults(), secrets: secrets)
        store.update { settings in
            hosts.forEach { settings.save($0) }
            settings.defaultHostID = defaultID
        }
        hosts.forEach { secrets.setSecret("secret-value-1234", for: $0.id) }
        return store
    }

    private func sampleHosts() -> [ImageHost] {
        var blog = ImageHost(name: "Blog images", provider: .r2,
                             endpoint: "https://8f2c1a.r2.cloudflarestorage.com", bucket: "blog-assets",
                             accessKeyID: "AKIAEXAMPLE", linkKind: .public)
        blog.customDomain = "https://img.example.com"
        blog.lastCheck = .init(succeeded: true, date: Date().addingTimeInterval(-3600))
        var work = ImageHost(name: "Team share", provider: .oss, bucket: "team-shots", accessKeyID: "LTAIEXAMPLE",
                             linkKind: .presigned)
        work.lastCheck = .init(succeeded: false, date: Date().addingTimeInterval(-600))
        let local = ImageHost(name: "Local MinIO", provider: .minio, endpoint: "http://127.0.0.1:9000",
                              bucket: "shots", accessKeyID: "minio")
        return [blog, work, local]
    }

    private func settings(root: URL, tag: String) async throws {
        let empty = store(hosts: [], defaultID: nil)
        try render(ImageHostSettingsSection(store: empty).padding(20), width: 680, name: "settings-empty-\(tag)",
                   root: root)
        let hosts = sampleHosts()
        let filled = store(hosts: hosts, defaultID: hosts[0].id)
        for dark in [false, true] {
            try render(ImageHostSettingsSection(store: filled).padding(20), width: 680,
                       name: "settings-list-\(tag)\(dark ? "-dark" : "")", root: root, dark: dark)
        }

        let ok = ImageHostSettingsModel(store: store(hosts: [], defaultID: nil),
                                        client: ImageHostClient(transport: FakeImageHostTransport()))
        ok.add(.r2)
        try render(ImageHostEditorSheet(model: ok), width: 560, name: "sheet-new-\(tag)", root: root)
        ok.draft?.host.endpoint = "https://8f2c1a.r2.cloudflarestorage.com"
        ok.draft?.host.bucket = "blog-assets"
        ok.draft?.host.accessKeyID = "AKIAEXAMPLE"
        ok.draft?.secret = "secret"
        ok.draft?.host.customDomain = "https://img.example.com"
        ok.testDraft()
        try await settle { ok.draftTest != .testing }
        try render(ImageHostEditorSheet(model: ok), width: 560, name: "sheet-test-ok-\(tag)", root: root)

        let denied = FakeImageHostTransport { _ in (403, Data("<Error><Code>AccessDenied</Code></Error>".utf8)) }
        let failing = ImageHostSettingsModel(store: store(hosts: [], defaultID: nil),
                                             client: ImageHostClient(transport: denied))
        failing.add(.minio)
        failing.draft?.host.bucket = "shots"
        failing.draft?.host.accessKeyID = "minio"
        failing.draft?.secret = "secret"
        failing.testDraft()
        try await settle { failing.draftTest != .testing }
        try render(ImageHostEditorSheet(model: failing), width: 560, name: "sheet-test-failed-\(tag)", root: root)
    }

    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 400 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }

    // MARK: Editor toolbar

    private func toolbar(root: URL, tag: String) throws {
        let targets = sampleHosts().enumerated().map { index, host in
            ScreenshotUploadTarget(id: host.id, name: host.name, provider: host.provider, isDefault: index == 0)
        }
        var state = ScreenshotEditorToolbarModel.State()
        state.uploadTargets = targets
        try render(ScreenshotEditorToolbar(state: state) { _ in }, name: "toolbar-\(tag)", root: root, dark: true)
        state.showsUploadMenu = true
        try render(ScreenshotEditorToolbar(state: state) { _ in }, name: "toolbar-menu-\(tag)", root: root, dark: true)
        state.showsUploadMenu = false
        state.uploadPrompt = .sensitive(count: 2, hostID: nil)
        try render(ScreenshotEditorToolbar(state: state) { _ in }, name: "toolbar-sensitive-\(tag)", root: root,
                   dark: true)
        state.uploadTargets = []
        state.uploadPrompt = .noHost
        try render(ScreenshotEditorToolbar(state: state) { _ in }, name: "toolbar-no-host-\(tag)", root: root,
                   dark: true)
    }

    // MARK: Toasts

    private func toasts(root: URL, tag: String, screenshot: Data) throws {
        let hosts = sampleHosts()
        func job(_ state: ImageHostUploadJob.State, host: ImageHost, format: UploadLinkFormat = .markdown)
            -> ImageHostUploadJob {
            ImageHostUploadJob(id: UUID(), hostID: host.id, hostName: host.name, provider: host.provider, state: state,
                               format: format, png: screenshot, pixelWidth: 1440, pixelHeight: 900,
                               createdAt: Date())
        }
        let link = "https://img.example.com/screenshots/2026/12/k3m9x2.png"
        let presigned = "http://127.0.0.1:9000/shots/screenshots/2026/12/p7q2.png?X-Amz-Algorithm=AWS4-HMAC-SHA256"
        let jobs = [
            job(.uploading(progress: 0.62), host: hosts[2]),
            job(.succeeded(url: link, expiresAt: nil), host: hosts[0]),
            job(.succeeded(url: presigned, expiresAt: Date().addingTimeInterval(7 * 86400)), host: hosts[1],
                format: .url),
            job(.failed(.accessDenied), host: hosts[1]),
        ]
        let thumbnail = NSImage(data: screenshot)!
        let thumbnails = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, thumbnail) })
        for (name, shown) in [("uploading", [jobs[0]]), ("success", [jobs[1]]), ("presigned", [jobs[2]]),
                              ("failed", [jobs[3]]), ("stack", [jobs[0], jobs[1], jobs[3]])] {
            for dark in [true, false] {
                try render(ScreenshotUploadToastStack(jobs: shown, thumbnails: thumbnails, hosts: hosts,
                                                      action: { _ in }, onHover: { _ in }),
                           name: "toast-\(name)-\(tag)\(dark ? "-dark" : "")", root: root, dark: dark)
            }
        }
    }

    // MARK: Clipboard

    private func clipboard(root: URL, tag: String, imageFile: URL) throws {
        let uploads = [
            ClipboardUpload(url: "https://img.example.com/screenshots/2026/12/k3m9x2.png", format: .markdown,
                            hostName: "Blog images", provider: .r2),
            ClipboardUpload(url: "http://127.0.0.1:9000/shots/screenshots/2026/12/p7q2.png?X-Amz-Signature=ab",
                            format: .url, hostName: "Local MinIO", provider: .minio,
                            expiresAt: Date().addingTimeInterval(7 * 86400)),
        ]
        var entries = uploads.enumerated().map { index, upload in
            ClipboardFeed.entry(for: ClipboardItem(
                id: UUID(), payload: .image, date: Date().addingTimeInterval(Double(-index * 90)), text: upload.text,
                filePaths: [], imagePath: imageFile.path, imagePixelWidth: 1440, imagePixelHeight: 900,
                byteSize: 284_000, contentHash: "upload-\(index)", sourceBundleID: "ai.gulu.app.typeflux",
                sourceAppName: "Typeflux", isPinned: false, upload: upload
            ))
        }
        entries.append(ClipboardTestSupport.entry(.text, text: "Release notes draft", sourceAppName: "Notes"))
        // The last pass has no image host configured: the Image Hosts tab is hidden.
        for (category, hosts) in [(ClipboardCategory.uploaded, true), (.all, true), (.all, false)] {
            let model = ClipboardPanelModel()
            model.showsImageHosts = hosts
            model.reset(entries: entries)
            model.category = category
            let variant = "\(category.rawValue)\(hosts ? "" : "-nohosts")"
            model.select(index: 0)
            let thumbnails = ClipboardThumbnailSession()
            thumbnails.begin(model)
            defer { thumbnails.end() }
            try render(ClipboardShelfView(thumbnails: thumbnails, model: model, focusRequest: 0)
                .environment(\.clipboardThumbnailCache, thumbnails.cache), width: 1200,
                       height: ClipboardShelfView.height, name: "clipboard-shelf-\(variant)-\(tag)",
                       root: root, dark: true, settle: 1.5)
            try render(ClipboardPanelView(thumbnails: thumbnails, model: model, focusRequest: 0)
                .environment(\.clipboardThumbnailCache, thumbnails.cache),
                       width: ClipboardPanelView.size(showsPreview: false).width, height: ClipboardPanelView.height,
                       name: "clipboard-list-\(variant)-\(tag)", root: root, dark: true, settle: 1.5)
        }
    }

    // MARK: Rendering

    /// A screenshot-like picture: a window with a title bar, a sidebar and text lines.
    private static func screenshot(width: Int = 1440, height: Int = 900) -> Data {
        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { rect in
            NSColor(calibratedRed: 0.93, green: 0.94, blue: 0.96, alpha: 1).setFill()
            rect.fill()
            NSColor.white.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 60, dy: 50), xRadius: 18, yRadius: 18).fill()
            NSColor(calibratedWhite: 0.9, alpha: 1).setFill()
            NSRect(x: 60, y: 50, width: rect.width - 120, height: 56).fill()
            NSColor(calibratedRed: 0.2, green: 0.45, blue: 0.95, alpha: 0.12).setFill()
            NSRect(x: 60, y: 106, width: 300, height: rect.height - 156).fill()
            let title: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 44)]
            ("Quarterly roadmap" as NSString).draw(at: NSPoint(x: 410, y: 150), withAttributes: title)
            for line in 0 ..< 9 {
                NSColor(calibratedWhite: 0.78, alpha: 1).setFill()
                NSBezierPath(roundedRect: NSRect(x: 410, y: 240 + line * 60, width: 820 - (line % 3) * 140,
                                                 height: 22), xRadius: 11, yRadius: 11).fill()
            }
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func render<V: View>(_ view: V, width: CGFloat? = nil, height: CGFloat? = nil, name: String, root: URL,
                                 dark: Bool = false, settle: TimeInterval = 0.15) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if let width { host.frame.size.width = width }
        host.layoutSubtreeIfNeeded()
        let fitting = host.fittingSize
        let size = NSSize(width: width ?? fitting.width, height: height ?? fitting.height)
        #expect(size.width > 0 && size.height > 0, "\(name) has no size")
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Thumbnails decode off the main thread; let them land before drawing.
        let deadline = Date().addingTimeInterval(keepsImages ? settle : 0.02)
        while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let scale: CGFloat = 2
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                   pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                   bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.94, alpha: 1)).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSGraphicsContext.restoreGraphicsState()
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: root.appendingPathComponent("\(name).png"))
        window.contentView = nil
    }
}
