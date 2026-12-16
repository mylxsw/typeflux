import AppKit
import Darwin
import XCTest
@testable import Typeflux

private final class PublicationGate: @unchecked Sendable {
    let lock = NSLock(), gate = DispatchSemaphore(value: 0)
    private var calls = 0
    var count: Int { lock.withLock { calls } }
    func wait() { lock.withLock { calls += 1 }; gate.wait() }
}
private actor PublicationExporter: ScreenRecordingExporting {
    var pending: CheckedContinuation<Void, Never>?
    var calls = 0
    var fail = false
    func export(source _: URL, destination: URL, format _: ScreenRecordingFormat, trim _: ScreenRecordingTrim,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        calls += 1
        try Data([4, 5, 6]).write(to: destination)
        for index in 0..<10_000 { progress(Double(index) / 10_000) }
        await withCheckedContinuation { pending = $0 }
        if fail { throw CocoaError(.fileWriteOutOfSpace) }
    }
    var ready: Bool { pending != nil }
    func resolve(fail: Bool = false) { self.fail = fail; pending?.resume(); pending = nil }
}

@MainActor final class RecordingPublicationIsolationTests: XCTestCase {
    private struct Fixture {
        let root: URL, source: URL, original: URL, destination: URL, files: ScreenRecordingFiles
        init() throws {
            root = try AskAttachmentFixture.directory()
            files = ScreenRecordingFiles(root: root.appendingPathComponent("sessions"))
            let session = try files.createSession(options: .init())
            source = session.appendingPathComponent("result.mp4")
            try Data([1, 2, 3]).write(to: source)
            original = session.appendingPathComponent("source.mov")
            try Data([7, 8, 9]).write(to: original)
            destination = root.appendingPathComponent("saved")
        }
        func prepare(rename: @escaping ScreenRecordingPublication.Rename = { try ScreenRecordingPublication.renameFile($0, $1, $2) },
                     gate: @escaping @Sendable () -> Void = {}) async throws -> ScreenRecordingPublication {
            try await ScreenRecordingPublication.prepare(source: source, directory: destination, format: .mp4,
                name: "Result", destination: nil, protectedRoot: files.root, rename: rename, beforeCopy: gate)
        }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }
    private func receipt(_ publication: ScreenRecordingPublication) throws -> ScreenRecordingPublication.Receipt {
        try JSONDecoder().decode(ScreenRecordingPublication.Receipt.self, from: Data(contentsOf: publication.receiptURL))
    }
    private func wait(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 { if await condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
        XCTFail("Publication did not settle")
    }
    func testPreparedBytesCommitOnceAndPersistIdentityWithoutDeletingOriginal() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        let publication = try await fixture.prepare()
        XCTAssertEqual(try receipt(publication).phase, .prepared)
        XCTAssertFalse(FileManager.default.fileExists(atPath: publication.destination.path))
        let result = try publication.commit { true }
        XCTAssertEqual(try Data(contentsOf: result), Data([1, 2, 3]))
        let saved = try receipt(publication)
        XCTAssertEqual(saved.phase, .published); XCTAssertEqual(saved.bytes, 3)
        XCTAssertEqual(saved.source, "result.mp4"); XCTAssertEqual(saved.destination, result.path)
        XCTAssertThrowsError(try publication.commit { XCTFail("Duplicate reached authorization"); return true })
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data([1, 2, 3]))
        XCTAssertEqual(try Data(contentsOf: fixture.original), Data([7, 8, 9]))
        let permissions = try FileManager.default.attributesOfItem(atPath: result.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
    }
    func testRevocationBeforeCommitLeavesDestinationUntouchedAndCleansOnlyPrivateStage() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        var publication: ScreenRecordingPublication? = try await fixture.prepare()
        let target = try XCTUnwrap(publication).destination, journal = try XCTUnwrap(publication).receiptURL
        XCTAssertThrowsError(try publication!.commit { false })
        XCTAssertEqual(try receipt(publication!).phase, .cancelled)
        publication = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.source.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
    }
    func testChangedSourceStageDestinationAndPinnedDirectoryRejectCommit() async throws {
        for kind in 0..<4 {
            let fixture = try Fixture(); defer { fixture.clean() }
            let publication = try await fixture.prepare()
            switch kind {
            case 0: try Data([9, 8]).write(to: fixture.source)
            case 1:
                let stage = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).first)
                try Data([9]).write(to: fixture.destination.appendingPathComponent(stage))
            case 2: try Data([9]).write(to: publication.destination)
            default: try FileManager.default.moveItem(at: fixture.destination, to: fixture.root.appendingPathComponent("moved"))
            }
            XCTAssertThrowsError(try publication.commit { XCTFail("Changed identity reached authorization"); return true })
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.source.path))
        }
    }
    func testUnknownRenameBeforeOrAfterEffectKeepsReceiptAndNeverRetries() async throws {
        for didRename in [false, true] {
            let fixture = try Fixture(); defer { fixture.clean() }
            let publication = try await fixture.prepare(rename: { fd, source, target in
                if didRename { try ScreenRecordingPublication.renameFile(fd, source, target) }
                throw CocoaError(.fileWriteUnknown)
            })
            XCTAssertThrowsError(try publication.commit { true }) { error in
                XCTAssertEqual(error.localizedDescription, L("recording.publicationUnknown"))
            }
            XCTAssertEqual(try receipt(publication).phase, .unknown)
            XCTAssertEqual(FileManager.default.fileExists(atPath: publication.destination.path), didRename)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.source.path))
            XCTAssertThrowsError(try publication.commit { true })
            let originalReceipt = try Data(contentsOf: publication.receiptURL)
            let next = try await fixture.prepare()
            let later = try next.commit { true }
            XCTAssertEqual(try Data(contentsOf: later), Data([1, 2, 3]))
            XCTAssertEqual(try Data(contentsOf: publication.receiptURL), originalReceipt)
            XCTAssertEqual(try receipt(publication).phase, .unknown)
            XCTAssertEqual(try Data(contentsOf: fixture.original), Data([7, 8, 9]))
            XCTAssertEqual(try Data(contentsOf: fixture.source), Data([1, 2, 3]))
            if didRename {
                XCTAssertEqual(try Data(contentsOf: publication.destination), Data([1, 2, 3]))
                XCTAssertNotEqual(later, publication.destination)
            }
        }
    }
    func testSparseOversizeLinksProtectedDestinationsAndMalformedTargetsFailBeforeCopy() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        let fd = open(fixture.source.path, O_WRONLY); XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(ftruncate(fd, off_t(ScreenRecordingPublication.maximumBytes + 1)), 0); close(fd)
        do { _ = try await fixture.prepare(); XCTFail("Oversize accepted") } catch {}
        try FileManager.default.removeItem(at: fixture.source)
        try FileManager.default.createSymbolicLink(at: fixture.source, withDestinationURL: fixture.source.deletingLastPathComponent().appendingPathComponent("source.mov"))
        do { _ = try await fixture.prepare(); XCTFail("Symlink accepted") } catch {}
        try FileManager.default.removeItem(at: fixture.source); try Data([1]).write(to: fixture.source)
        for dir in [fixture.files.root, fixture.files.root.appendingPathComponent("child")] {
            do { _ = try await fixture.files.preparePublication(fixture.source, in: dir, format: .mp4); XCTFail("Session destination accepted") } catch {}
        }
        try FileManager.default.createDirectory(at: fixture.destination, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.destination.appendingPathComponent("Result.mp4"), withDestinationURL: fixture.source)
        do { _ = try await fixture.prepare(); XCTFail("Linked target accepted") } catch {}
        do {
            _ = try await ScreenRecordingPublication.prepare(source: fixture.source, directory: URL(string: "https://example.invalid")!,
                format: .mp4, name: nil, destination: nil, protectedRoot: fixture.files.root)
            XCTFail("Remote destination accepted")
        } catch {}
    }
    func testReceiptQuotaAndEarlierPartialOutputPreventDestructiveSuccessCleanup() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        let folder = fixture.source.deletingLastPathComponent()
        try Data([99]).write(to: folder.appendingPathComponent("earlier-partial.gif"))
        let published = try await commitPrepared(fixture)
        XCTAssertEqual(try Data(contentsOf: published), Data([1, 2, 3]))

        let earlier = folder.appendingPathComponent("earlier-partial.gif")
        for index in 0..<14 {
            try Data([1]).write(to: folder.appendingPathComponent(".publication-\(index).json"))
        }
        let left = Task { try await fixture.prepare() }
        let right = Task { try await fixture.prepare() }
        let contenders = await [left.result, right.result]
        let admitted = contenders.compactMap { try? $0.get() }
        XCTAssertEqual(admitted.count, 1)
        let last = try XCTUnwrap(admitted.first)
        XCTAssertEqual(try receipt(last).phase, .prepared)
        let retained = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(retained.filter { $0.hasPrefix(".publication-") }.count, 16)
        do { _ = try await fixture.prepare(); XCTFail("Receipt quota accepted") } catch {}
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), Set(retained))
        XCTAssertEqual(try Data(contentsOf: earlier), Data([99]))
        XCTAssertEqual(try Data(contentsOf: fixture.original), Data([7, 8, 9]))
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data([1, 2, 3]))
    }

    private func commitPrepared(_ fixture: Fixture) async throws -> URL {
        let publication = try await fixture.prepare()
        return try publication.commit { true }
    }

    func testSameNameContendersNeverReplaceTheWinner() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let first = try await fixture.prepare()
        let second = try await fixture.prepare()
        XCTAssertEqual(first.destination, second.destination)
        let winner = Data([42, 43])
        XCTAssertThrowsError(try first.commit {
            // Introduce the competitor after the destination identity check.
            do {
                try winner.write(to: first.destination, options: .withoutOverwriting)
                return true
            } catch {
                XCTFail("Failed to create the competing file: \(error)")
                return false
            }
        })
        XCTAssertEqual(try receipt(first).phase, .unknown)
        XCTAssertThrowsError(try second.commit { XCTFail("An occupied target reached authorization"); return true })
        XCTAssertEqual(try Data(contentsOf: first.destination), winner)
        XCTAssertEqual(try Data(contentsOf: fixture.original), Data([7, 8, 9]))
        XCTAssertEqual(try Data(contentsOf: fixture.source), Data([1, 2, 3]))
    }

    func testCancelledUncooperativePreparationRetainsBothAdmissionsUntilCompletion() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        let gate = PublicationGate()
        let first = Task { try await fixture.prepare(gate: { gate.wait() }) }
        let second = Task { try await fixture.prepare(gate: { gate.wait() }) }
        try await wait { gate.count == 2 }
        first.cancel(); second.cancel()
        do { _ = try await fixture.prepare(); XCTFail("Cancelled host work released admission early") } catch {}
        let cancelled = Task { try await fixture.prepare(gate: { XCTFail("Cancelled task dispatched copy") }) }
        cancelled.cancel(); _ = await cancelled.result
        gate.gate.signal(); gate.gate.signal()
        do { _ = try await first.value; XCTFail("Cancelled result returned") } catch {}
        do { _ = try await second.value; XCTFail("Cancelled result returned") } catch {}
        let publication = try await fixture.prepare(); XCTAssertEqual(try receipt(publication).phase, .prepared)
    }
    func testCancelledPreparedCommitDoesNotAuthorizeOrPublish() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }; let publication = try await fixture.prepare()
        let task = Task { try publication.commit { XCTFail("Cancelled commit authorized"); return true } }
        task.cancel(); do { _ = try await task.value; XCTFail("Cancelled commit succeeded") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: publication.destination.path))
    }
    func testProgressIsFiniteMonotonicAndCoalesced() {
        let progress = ScreenRecordingProgressBuffer()
        for value in [-1, .nan, .infinity, 0.7, 0.2, 2] { progress.offer(value) }
        XCTAssertEqual(progress.latest, 1)
    }
    func testCoordinatorRejectsDuplicateAndRevokedLateExportWithoutCopyOrSourceDeletion() async throws {
        let exporter = PublicationExporter(), fixture = ScreenRecordingCoordinatorTests.Fixture(exporter: exporter)
        fixture.model.loadTimeline = { _ in .init() }
        await fixture.recording(); fixture.model.stop(); await fixture.model.pendingTask?.value
        let source = try XCTUnwrap(fixture.model.sourceURL)
        fixture.model.export(copy: true); fixture.model.export(copy: true)
        try await wait { await exporter.ready }
        fixture.model.retirePreview(); await exporter.resolve()
        await fixture.model.pendingTask?.value
        let count = await exporter.calls; XCTAssertEqual(count, 1)
        XCTAssertNil(fixture.model.savedURL); XCTAssertNil(fixture.copiedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        let retained = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
        XCTAssertTrue(retained.contains { $0.hasSuffix(".mp4") })
        await fixture.clean()
    }
    func testCoordinatorPartialFailureAndSourceMutationNeverPublish() async throws {
        for failure in [true, false] {
            let exporter = PublicationExporter(), fixture = ScreenRecordingCoordinatorTests.Fixture(exporter: exporter)
            fixture.model.loadTimeline = { _ in .init() }
            await fixture.recording(); fixture.model.stop(); await fixture.model.pendingTask?.value
            let source = try XCTUnwrap(fixture.model.sourceURL)
            fixture.model.export(copy: true); try await wait { await exporter.ready }
            if !failure { try Data([99]).write(to: source) }
            await exporter.resolve(fail: failure); await fixture.model.pendingTask?.value
            XCTAssertEqual(fixture.model.state, .preview); XCTAssertNotNil(fixture.model.error)
            XCTAssertNil(fixture.model.savedURL); XCTAssertNil(fixture.copiedURL)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path).contains { $0.hasSuffix(".mp4") })
            await fixture.clean()
        }
    }
    func testSuccessfulExportKeepsOriginalInLegacySessionWithoutOlderOutput() async throws {
        let fixture = ScreenRecordingCoordinatorTests.Fixture()
        fixture.model.loadTimeline = { _ in .init() }
        await fixture.recording(); fixture.model.stop(); await fixture.model.pendingTask?.value
        let source = try XCTUnwrap(fixture.model.sourceURL)
        let originalBytes = try Data(contentsOf: source)
        let session = source.deletingLastPathComponent()
        try FileManager.default.removeItem(at: session.appendingPathComponent("source-kind.txt"))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: session.path)), ["source.mov", "options.json"])

        fixture.model.export()
        await fixture.model.pendingTask?.value
        XCTAssertEqual(fixture.model.state, .completed)
        XCTAssertNotNil(fixture.model.savedURL)
        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: session.path).contains { $0.hasSuffix(".mp4") })
        await fixture.clean()
    }

    func testSuccessfulLaterExportRetainsEarlierFailedOutputAndOriginal() async throws {
        let exporter = PublicationExporter()
        let fixture = ScreenRecordingCoordinatorTests.Fixture(exporter: exporter)
        fixture.model.loadTimeline = { _ in .init() }
        await fixture.recording(); fixture.model.stop(); await fixture.model.pendingTask?.value
        let source = try XCTUnwrap(fixture.model.sourceURL)
        let originalBytes = try Data(contentsOf: source)
        let directory = source.deletingLastPathComponent()
        // Legacy sessions might have neither source-kind metadata nor any earlier artifacts.
        try FileManager.default.removeItem(at: directory.appendingPathComponent("source-kind.txt"))
        fixture.model.export()
        try await wait { await exporter.ready }
        await exporter.resolve(fail: true)
        await fixture.model.pendingTask?.value
        XCTAssertEqual(fixture.model.state, .preview)
        XCTAssertNil(fixture.model.savedURL)
        let earlier = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "mp4" })
        let earlierBytes = try Data(contentsOf: earlier)

        fixture.model.export()
        try await wait { await exporter.ready }
        await exporter.resolve()
        await fixture.model.pendingTask?.value
        XCTAssertEqual(fixture.model.state, .completed)
        let saved = try XCTUnwrap(fixture.model.savedURL)
        XCTAssertEqual(try Data(contentsOf: saved), Data([4, 5, 6]))
        XCTAssertEqual(try Data(contentsOf: earlier), earlierBytes)
        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        await fixture.clean()
    }

    func testSaveAsRejectsDestinationChangesDuringEncodingAndCanRetry() async throws {
        for change in SaveAsChange.allCases {
            let exporter = PublicationExporter()
            let fixture = ScreenRecordingCoordinatorTests.Fixture(exporter: exporter)
            fixture.model.loadTimeline = { _ in .init() }
            await fixture.recording(); fixture.model.stop(); await fixture.model.pendingTask?.value
            let source = try XCTUnwrap(fixture.model.sourceURL)
            let original = try Data(contentsOf: source)
            fixture.model.setTrimStart(0.1)
            fixture.model.setTrimEnd(0.9)
            fixture.model.setRate(2)
            fixture.model.fileName = "Keep edits"
            let edit = fixture.model.edit
            let trim = [fixture.model.trimStart, fixture.model.trimEnd]
            let folder = fixture.model.destinationDirectory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent("Explicit.mp4")
            let previous = Data([11, 12])
            let competing = Data([21, 22, 23])
            if change != .created { try previous.write(to: target) }

            let panel = ScreenRecordingSavePanelSelection(format: .mp4, capture: fixture.model.captureSaveAsDestination)
            try panel.captureSelection("Explicit", in: folder)
            fixture.model.export(approvedDestination: try panel.approvedDestination(for: target))
            try await wait { await exporter.ready }
            let moved = try change.write(competing, at: target)
            await exporter.resolve()
            await fixture.model.pendingTask?.value

            XCTAssertEqual(fixture.model.state, .preview, "\(change)")
            XCTAssertEqual(fixture.model.error, L("recording.publicationUnavailable"))
            XCTAssertNil(fixture.model.savedURL)
            XCTAssertTrue(fixture.publishedURLs.isEmpty)
            XCTAssertEqual(try Data(contentsOf: target), competing)
            XCTAssertEqual(try Data(contentsOf: source), original)
            if let moved { XCTAssertEqual(try Data(contentsOf: moved), previous) }
            XCTAssertEqual(fixture.model.fileName, "Keep edits")
            XCTAssertEqual(fixture.model.edit, edit)
            XCTAssertEqual([fixture.model.trimStart, fixture.model.trimEnd], trim)

            let retry = folder.appendingPathComponent("Retry.mp4")
            try panel.captureSelection(retry.lastPathComponent, in: folder)
            fixture.model.export(approvedDestination: try panel.approvedDestination(for: retry))
            try await wait { await exporter.ready }
            await exporter.resolve()
            await fixture.model.pendingTask?.value
            XCTAssertEqual(fixture.model.state, .completed)
            XCTAssertEqual(fixture.model.savedURL?.resolvingSymlinksInPath(), retry.resolvingSymlinksInPath())
            XCTAssertEqual(try Data(contentsOf: retry), Data([4, 5, 6]))
            XCTAssertEqual(try Data(contentsOf: target), competing)
            XCTAssertEqual(try Data(contentsOf: source), original)
            await fixture.clean()
        }
    }

    func testAccountRevocationAndOwnerReleaseFenceUncooperativeEncoder() async throws {
        for release in [false, true] {
            let exporter = PublicationExporter()
            var fixture: ScreenRecordingCoordinatorTests.Fixture? = .init(exporter: exporter)
            fixture!.model.loadTimeline = { _ in .init() }
            await fixture!.recording(); fixture!.model.stop(); await fixture!.model.pendingTask?.value
            let source = try XCTUnwrap(fixture!.model.sourceURL), root = fixture!.root, suite = fixture!.suite
            weak var model = fixture!.model
            fixture!.model.export(copy: true); let task = fixture!.model.pendingTask
            try await wait { await exporter.ready }
            if release { fixture = nil; XCTAssertNil(model) }
            else { NotificationCenter.default.post(name: .authDidLogout, object: nil) }
            await exporter.resolve(); await task?.value
            XCTAssertNil(model?.savedURL); XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
            if let fixture { await fixture.clean() }
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

}

private enum SaveAsChange: CaseIterable {
    case created, modified, replaced, movedDirectory

    func write(_ bytes: Data, at target: URL) throws -> URL? {
        var previous: URL?
        switch self {
        case .created, .modified:
            break
        case .replaced:
            let moved = target.deletingLastPathComponent().appendingPathComponent("Previous.mp4")
            try FileManager.default.moveItem(at: target, to: moved)
            previous = moved
        case .movedDirectory:
            let parent = target.deletingLastPathComponent()
            let moved = parent.deletingLastPathComponent().appendingPathComponent("previous-folder")
            try FileManager.default.moveItem(at: parent, to: moved)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            previous = moved.appendingPathComponent(target.lastPathComponent)
        }
        try bytes.write(to: target)
        return previous
    }
}
