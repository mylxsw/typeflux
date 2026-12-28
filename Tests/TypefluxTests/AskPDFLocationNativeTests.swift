import AppKit
import CoreText
import ImageIO
import SwiftUI
import Testing
@testable import Typeflux
import TypefluxMediaRuntime

@MainActor private final class PDFNativeSearch: SemanticFileSearching {
    var isEnabled = true
    let hit: AskFileHit
    init(_ hit: AskFileHit) { self.hit = hit }
    func search(_ text: String, type: AskFileType, limit: Int) async -> [AskFileHit] { [hit] }
}

@Suite("PDF native open capability", .exclusiveUIState)
@MainActor
struct AskPDFLocationNativeTests {
    private func indexedHit(_ root: URL) throws -> AskFileHit {
        let url = root.appendingPathComponent("invoice.pdf")
        var box = CGRect(x: 0, y: 0, width: 500, height: 500)
        let pdf = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for text in ["First page", "Invoice INV-739204 approved", "Last page"] {
            pdf.beginPDFPage(nil)
            pdf.textPosition = CGPoint(x: 30, y: 300)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String):
                    CTFontCreateWithName("Helvetica" as CFString, 24, nil)
            ])), pdf)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let store = try SemanticFileStore(url: root.appendingPathComponent("index.sqlite"))
        let reader = AskFileReader(timeout: 10)
        defer { reader.stop() }
        var state: SemanticFileStore.JobState = .partial
        for _ in 0 ..< 4 where state == .partial {
            state = try SemanticFileIndexer.index(url.path, scope: semanticScope(root.path), store: store,
                                                 reader: reader, encoder: SemanticFixtureEncoder(), media: nil,
                                                 cancelled: { false }, checkpoint: {}, waitForIdle: {})
        }
        #expect(state == .done)
        return try #require(store.lexicalSearch(text: "INV-739204", query: .init("INV-739204"), type: .pdf,
                                               scope: semanticScope(root.path), limit: 5, cancelled: { false }).first)
    }

    @Test func `pdf preview drops obsolete page requests`() async throws {
        let root = try semanticFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let hit = try indexedHit(root)
        let info = try await AskFilePreviewRenderer.metadata(hit, readText: false)
        let worker = MediaWorker(timeout: 3)
        let content = try await AskFilePreviewRenderer.generate(
            hit, kind: .pdf, pixels: CGSize(width: 500, height: 500), info: info, worker: worker
        )
        #expect(content.pageNumbers == [2])
        for version in [nil, "obsolete"] as [String?] {
            var stale = hit
            stale.evidence?.version = version
            let fallback = try await AskFilePreviewRenderer.generate(
                stale, kind: .pdf, pixels: CGSize(width: 500, height: 500), info: info, worker: worker
            )
            #expect(fallback.pageNumbers == [1, 2, 3])
        }
        for page in [0, 99] {
            var invalid = hit
            invalid.evidence?.page = page
            let fallback = try await AskFilePreviewRenderer.generate(
                invalid, kind: .pdf, pixels: CGSize(width: 500, height: 500), info: info, worker: worker
            )
            #expect(fallback.pageNumbers == [1, 2, 3])
        }
    }

}
