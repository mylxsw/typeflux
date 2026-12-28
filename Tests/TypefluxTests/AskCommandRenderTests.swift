import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct AskDroppedAttachmentTests {


    @Test func droppedProvidersBecomeSources() async throws {
        let dir = try AskAttachmentFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try "a".write(to: file, atomically: true, encoding: .utf8)
        let png = AskAttachmentFixture.encode(AskAttachmentFixture.image(width: 4, height: 4), type: .png)
        let image = NSItemProvider(item: png as NSData, typeIdentifier: UTType.png.identifier)
        image.suggestedName = "drop.png"
        let fileProvider = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let sources = await AskAttachmentSource.load(from: [fileProvider, image, NSItemProvider()])
        #expect(sources.count == 2)
        #expect(sources.first == .file(file))
        if case let .image(data, name) = sources.last { #expect(name == "drop.png"); #expect(!data.isEmpty) } else { Issue.record("expected image") }
    }
}
