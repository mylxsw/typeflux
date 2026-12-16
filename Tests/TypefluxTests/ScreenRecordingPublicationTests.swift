import Foundation
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor struct ScreenRecordingPublicationTests {
    @Test func `named publication preserves collisions and explicit save as replaces chosen file`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source")
        try Data([1, 2, 3]).write(to: source)
        let directory = root.appendingPathComponent("output")
        let files = ScreenRecordingFiles(root: root.appendingPathComponent("sessions"))
        let first = try await files.preparePublication(source, in: directory, format: .mp4, name: "Demo").commit { true }
        let second = try await files.preparePublication(source, in: directory, format: .mp4, name: "Demo").commit { true }
        #expect(first.lastPathComponent == "Demo.mp4")
        #expect(second.lastPathComponent == "Demo (2).mp4")
        try Data([4]).write(to: source)
        #expect(try await files.preparePublication(source, in: directory, format: .mp4, approvedDestination: files.captureDestination(first)).commit { true } == first)
        #expect(try Data(contentsOf: first) == Data([4]))
        await #expect(throws: (any Error).self) { _ = try await files.preparePublication(
            source,
            in: directory,
            format: .mp4,
            approvedDestination: files.captureDestination(root.appendingPathComponent("escape.mp4"))
        ) }
        let chosen = directory.appendingPathComponent("Chosen.mp4")
        let published = try await files.preparePublication(source, in: directory, format: .mp4, approvedDestination: files.captureDestination(chosen)).commit { true }
        #expect(published.resolvingSymlinksInPath() == chosen.resolvingSymlinksInPath())
        #expect(try (FileManager.default.contentsOfDirectory(atPath: directory.path))
            .allSatisfy { !$0.hasPrefix(".typeflux-") })
    }

    @Test(arguments: [false, true])
    func `unknown replacement retains the approved file and reports an uncertain result`(didRename: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("output")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source")
        let selected = destination.appendingPathComponent("chosen.mp4")
        try Data([1]).write(to: source)
        try Data([2]).write(to: selected)
        let files = ScreenRecordingFiles(root: root.appendingPathComponent("sessions"))
        let approved = try files.captureDestination(selected)
        let publication = try await ScreenRecordingPublication.prepare(source: source, directory: destination, format: .mp4,
            name: nil, destination: approved, protectedRoot: files.root, rename: { fd, stage, target in
                if didRename { try ScreenRecordingPublication.renameFile(fd, stage, target) }
                throw CocoaError(.fileWriteUnknown)
            })
        #expect(throws: ScreenRecordingPublication.Failure.unknown) { try publication.commit { true } }
        let receipt = try JSONDecoder().decode(ScreenRecordingPublication.Receipt.self, from: Data(contentsOf: publication.receiptURL))
        #expect(receipt.phase == .unknown)
        if didRename {
            let backup = try #require(receipt.displacedName)
            #expect(try Data(contentsOf: destination.appendingPathComponent(backup)) == Data([2]))
        } else {
            #expect(receipt.displacedName == nil)
        }
        #expect(try Data(contentsOf: selected) == (didRename ? Data([1]) : Data([2])))
        #expect(try Data(contentsOf: source) == Data([1]))
    }

    @Test func `unicode names stay within filesystem byte limits`() {
        let value = ScreenRecordingLayout.fileName(String(repeating: "录", count: 180))
        #expect(value.utf8.count <= 220)
        #expect(!value.isEmpty)
    }
}
