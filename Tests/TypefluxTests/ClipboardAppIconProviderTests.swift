import AppKit
import SwiftUI
import TypefluxMediaProtocol
import XCTest
@testable import Typeflux

private actor SourceIconCalls {
    var values: [MediaNativeIcon] = []
    func append(_ value: MediaNativeIcon) { values.append(value) }
}
private actor SourceIconPending {
    var continuation: CheckedContinuation<AskFilePreviewPDF.Result, Error>?
    func read() async throws -> AskFilePreviewPDF.Result { try await withCheckedThrowingContinuation { continuation = $0 } }
    var started: Bool { continuation != nil }
    func finish(_ value: AskFilePreviewPDF.Result) { continuation?.resume(returning: value); continuation = nil }
}

@MainActor final class ClipboardAppIconProviderTests: XCTestCase {
    private func result() -> AskFilePreviewPDF.Result {
        let context = CGContext(data: nil, width: 56, height: 56, bitsPerComponent: 8, bytesPerRow: 224,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 1, alpha: 1)); context.fill(.init(x: 0, y: 0, width: 56, height: 56))
        return .init(images: [context.makeImage()!], numbers: [], pages: 0)
    }
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/source-icon-validation")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url
    }
    func testDescriptorsPreserveSourceAndRejectMalformedIDsWithoutDiscovery() throws {
        let entry = ClipboardTestSupport.entry(.text, sourceBundleID: "fixture.source", sourceAppName: "Source")
        XCTAssertEqual(ClipboardAppIconProvider.target(for: entry), .init(kind: .application, value: "fixture.source"))
        XCTAssertNil(ClipboardAppIconProvider.target(for: ClipboardTestSupport.entry(.image)))
        for id in ["", "../application", "file:///app", "com.app\0secret", "日本語", String(repeating: "a", count: 257)] {
            XCTAssertNil(ClipboardAppIconProvider.target(bundleID: id))
        }
        XCTAssertNotNil(ClipboardAppIconProvider.target(bundleID: String(repeating: "a", count: 256)))
        XCTAssertEqual(ClipboardAppIconProvider.target(for: ClipboardTestSupport.entry(.voice))?.value, "ai.gulu.app.typeflux")
        let directory = try AskAttachmentFixture.directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let app = directory.appendingPathComponent("Private.app"), contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "fixture.unregistered", "CFBundlePackageType": "APPL"],
            format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: app))
        XCTAssertEqual(ClipboardAppIconProvider.target(for: ClipboardTestSupport.entry(.voice), ownBundle: bundle),
            .init(kind: .file, value: bundle.bundleURL.path))
    }
    func testBrowserDescriptorsKeepActionsAndOriginWithoutHostDiscovery() throws {
        var entry = AskBrowserSearchEntry(id: "tab", kind: .tab, browser: .chrome, title: "Site", url: "https://user:secret@example.test/private?q=token",
            target: .init(browser: .chrome, windowID: "1", tabID: "2", index: 1, url: "https://example.test"))
        let tab = entry.item(settings: .init())
        XCTAssertEqual(tab.icon, .websiteIcon(URL(string: "https://example.test/favicon.ico")!, fallback: nil, application: entry.browser.bundleID))
        XCTAssertEqual(tab.actions.count, 2)
        entry.kind = .bookmark; entry.target = nil
        XCTAssertEqual(entry.item(settings: .init()).icon, .application(entry.browser.bundleID))
        XCTAssertNil(AskPluginItemIcon.image(.application(entry.browser.bundleID)))
        entry.url = "javascript:alert(1)"
        XCTAssertFalse(entry.item(settings: .init()).valid)
    }
    func testRealHelperFinderAndMissingSourceFailWithoutApplicationLaunch() async throws {
        let folder = try folder()
        let worker = MediaWorker(run: { request, cancelled in
            var request = request; request.environment["LLVM_PROFILE_FILE"] = folder.appendingPathComponent("helper-%p.profraw").path
            return try ManagedProcess().runBlocking(request, isCancelled: cancelled)
        })
        let target = try XCTUnwrap(ClipboardAppIconProvider.target(bundleID: "com.apple.finder"))
        let pixels = try await AskFinderIcon.decode(target, worker: worker)
        XCTAssertEqual(pixels.images.first?.width, 56)
        do { _ = try await AskFinderIcon.decode(.init(kind: .application, value: "fixture.absent.source.application"), worker: worker); XCTFail() } catch {}
        await worker.shutdown(); XCTAssertEqual(worker.activeCount, 0)
    }
    func testSessionReleaseRetiresDisplayedPixels() async throws {
        var session: SettingsImageSession? = SettingsImageSession()
        session?.setVisible(true)
        let access = try XCTUnwrap(session?.access), pixels = result()
        let model = AskContextImageModel(maximumEdge: 56, decode: { _ in pixels })
        await model.load("source", access: access)
        session = nil
        for _ in 0..<100 { if model.image == nil { break }; try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(model.image); XCTAssertFalse(access.allows())
    }
}
