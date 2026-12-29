import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import Typeflux

func semanticTestImage(_ url: URL, red: Bool = true) throws {
    let context = try #require(CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8,
        bytesPerRow: 2048, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
    context.setFillColor(CGColor(srgbRed: red ? 1 : 0, green: 0, blue: red ? 0 : 1, alpha: 1))
    context.fill(CGRect(x: 30, y: 30, width: 452, height: 452))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
}

@Suite("Isolated native media extraction", .serialized)
struct SemanticMediaExtractorTests {
    private func request(_ file: URL, root: URL) throws -> AskFileReadRequest {
        let scratch = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return .init(operation: .media, path: file.path, scope: semanticScope(root.path), scratch: scratch.path)
    }

    @Test func safePathsAndScratchPermissionsAreEnforcedBeforeDecoding() throws {
        let root = try semanticFixture(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("image.png")
        try semanticTestImage(file)
        func response(_ request: AskFileReadRequest, mounts: AskFileMounts = .init(excluded: [])) throws
            -> AskFileReadResponse {
            try SemanticMediaExtractor.extract(request, mounts: mounts, emit: { _ in })
        }
        #expect(try response(.init(operation: .media, path: file.path)).error == EACCES)
        var input = try request(file, root: root)
        #expect(try response(input, mounts: .init(excluded: [root.path])).skippedMounts == [root.path])
        input.scratch = root.path + "/missing"
        #expect(try response(input).error == EACCES)
        input = try request(file, root: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: input.scratch!)
        #expect(try response(input).error == EACCES)
        let link = root.appendingPathComponent("alias.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(try response(request(link, root: root)).error != nil)
        let folder = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: root)
        #expect(try response(request(folder.appendingPathComponent("image.png"), root: root)).error != nil)
        #expect(try response(request(root.appendingPathComponent("absent.png"), root: root)).error != nil)
        #expect(try response(request(root.appendingPathComponent("notes.pdf"), root: root)).error == EACCES)
        try Data("invalid".utf8).write(to: file)
        #expect(try response(request(file, root: root)).error == EILSEQ)
        #expect(throws: (any Error).self) { try SemanticMediaExtractor.image(file, to: root) }
        #expect(throws: (any Error).self) { try SemanticMediaExtractor.wave(Data(), to: root) }
    }

    @Test func mediaMetadataDoesNotInheritTheDocumentSizeCap() throws {
        let root = try semanticFixture(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("large.mov")
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(16 * 1024 * 1024 + 1)); try handle.close()
        let info = AskFileWorkerCommand.handle(.init(operation: .content, path: file.path,
                                                     scope: semanticScope(root.path), readText: false))
        #expect(info.error == nil && info.fileSize == Int64(16 * 1024 * 1024 + 1))
        #expect(AskFileWorkerCommand.handle(.init(operation: .content, path: file.path,
                                                  scope: semanticScope(root.path))).error == EINVAL)
    }
}
