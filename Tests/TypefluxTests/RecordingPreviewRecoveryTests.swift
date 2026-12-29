import AppKit
import AVFoundation
import SwiftUI
import Testing
import TypefluxMediaProtocol
@testable import Typeflux

private final class RecoverableRecordingPlayback: ClipboardPlaybackClient, @unchecked Sendable {
    func request(_ kind: MediaPlaybackMessage.Kind, fraction: Double?) async throws -> MediaPlaybackState {
        var state = MediaPlaybackState(phase: .paused, elapsed: 0, duration: 2)
        state.video = true
        state.frame = .init(width: 64, height: 32, time: 0)
        state.pixels = Data(repeating: 180, count: 64 * 32 * 4)
        return state
    }
    func request(_ kind: MediaPlaybackMessage.Kind, fraction: Double?, range: MediaPlaybackRange?,
                 mix: MediaPlaybackMix?) async throws -> MediaPlaybackState {
        try await request(kind, fraction: fraction)
    }
    func retainPixels(_ reservation: AskToolPixelBudget.Lease) throws {}
    func stop() {}
}

private final class RecordingPreviewAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    let failures: Int
    init(failures: Int = 0) { self.failures = failures }
    var calls: Int { lock.withLock { count } }
    func next() throws {
        try lock.withLock {
            count += 1
            if count <= failures { throw MediaFailure.unavailable }
        }
    }
}

@Suite("Recording preview recovery", .exclusiveUIState)
@MainActor
struct RecordingPreviewRecoveryTests {
    private func fixture(failures: Int = 0, renameOriginal: ScreenRecordingPublication.Rename? = nil) -> ScreenRecordingCoordinatorTests.Fixture {
        let attempts = RecordingPreviewAttempts(failures: failures)
        return .init(playback: ClipboardAudioPlayback(video: true, open: { _ in
            try attempts.next()
            return RecoverableRecordingPlayback()
        }), renameOriginal: renameOriginal)
    }

    private func preview(_ fixture: ScreenRecordingCoordinatorTests.Fixture) async {
        await fixture.recording(); fixture.model.stop(); await fixture.model.pendingTask?.value
    }

    @Test func previewFailureLeavesEditingAvailableThroughTimeline() async throws {
        let fixture = fixture(failures: 1), timeline = RecordingPreviewAttempts()
        fixture.model.loadMetadata = { _ in throw MediaFailure.unavailable }
        fixture.model.loadTimeline = { _ in
            try timeline.next()
            return .init(size: CGSize(width: 640, height: 360), fps: 30, fileBytes: 100_000, audio: .absent, duration: 2)
        }
        await preview(fixture)
        let source = try #require(fixture.model.sourceURL)
        try await SettingsBehaviorTestSupport.wait { fixture.model.media.audio == .absent }
        #expect(fixture.model.playback.failed && fixture.model.canExport)
        #expect(timeline.calls == 1)
        fixture.model.trimStart = 0.2
        fixture.model.trimEnd = 1.5
        fixture.model.reloadPreviewPlayback(); await fixture.model.pendingTask?.value
        #expect(fixture.model.playback.isLoaded && fixture.model.error == nil)
        #expect(fixture.model.duration == 2 && fixture.model.trimStart == 0.2 && fixture.model.trimEnd == 1.5)
        #expect(fixture.model.previewOutputSize == CGSize(width: 640, height: 360))
        #expect(fixture.model.canExport)
        #expect(fixture.engine.starts == 1 && fixture.engine.stops == 1)
        #expect(fixture.model.sourceURL == source && FileManager.default.fileExists(atPath: source.path))
        await fixture.clean()
    }
}

extension RecordingPreviewRecoveryTests {
    private func previewWithoutMediaServices() async throws -> (ScreenRecordingCoordinatorTests.Fixture, URL) {
        let fixture = fixture(failures: .max)
        fixture.model.loadMetadata = { _ in throw MediaFailure.unavailable }
        fixture.model.loadTimeline = { _ in throw MediaFailure.unavailable }
        await preview(fixture)
        try await SettingsBehaviorTestSupport.wait { fixture.model.canSaveOriginal && !fixture.model.isTimelineLoading }
        #expect(fixture.model.playback.failed && !fixture.model.canExport)
        return (fixture, try #require(fixture.model.sourceURL))
    }

    @Test func originalSaveUsesNoMediaServiceAndPreservesBytes() async throws {
        let (fixture, source) = try await previewWithoutMediaServices()
        let original = try Data(contentsOf: source)
        let folder = fixture.model.destinationDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fixture.model.fileName = "Offline media services"
        #expect(ScreenRecordingWindowController.performEditorCharacter("]", on: fixture.model))
        #expect(fixture.model.edit.rate != 1)
        #expect(fixture.model.exportSummary.contains(ScreenRecordingEdit.rateTitle(fixture.model.edit.rate)))
        #expect(!fixture.model.exportSummary.contains(L("recording.outputSeconds", 0.0)))
        let existing = folder.appendingPathComponent("Offline media services.mov")
        try Data([42]).write(to: existing)
        fixture.model.saveOriginal()
        await fixture.model.pendingTask?.value
        let saved = try #require(fixture.model.originalSavedURL)
        #expect(saved.lastPathComponent == "Offline media services (2).mov")
        #expect(try Data(contentsOf: saved) == original)
        #expect(try Data(contentsOf: existing) == Data([42]))
        #expect(try Data(contentsOf: source) == original)
        await fixture.clean()
    }

    @Test(arguments: [false, true])
    func originalSaveReportsUnknownRenameAndRetainsSource(didRename: Bool) async throws {
        let fixture = fixture(failures: .max, renameOriginal: { fd, stage, target in
            if didRename { try ScreenRecordingPublication.renameFile(fd, stage, target) }
            throw CocoaError(.fileWriteUnknown)
        })
        fixture.model.loadMetadata = { _ in throw MediaFailure.unavailable }
        fixture.model.loadTimeline = { _ in throw MediaFailure.unavailable }
        await preview(fixture)
        try await SettingsBehaviorTestSupport.wait { fixture.model.canSaveOriginal }
        let source = try #require(fixture.model.sourceURL)
        let bytes = try Data(contentsOf: source)
        fixture.model.fileName = "Uncertain original"
        let output = fixture.model.destinationDirectory.appendingPathComponent("Uncertain original.mov")
        fixture.model.saveOriginal(); await fixture.model.pendingTask?.value
        #expect(fixture.model.error == L("recording.publicationUnknown"))
        #expect(fixture.model.originalSavedURL == nil && fixture.model.savedURL == nil)
        #expect(fixture.model.state == .preview)
        let receipts = try FileManager.default.contentsOfDirectory(at: source.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".publication-") }
        #expect(receipts.count == 1)
        let receipt = try JSONDecoder().decode(ScreenRecordingPublication.Receipt.self, from: Data(contentsOf: #require(receipts.first)))
        #expect(receipt.phase == .unknown)
        #expect(FileManager.default.fileExists(atPath: output.path) == didRename)
        if didRename { #expect(try Data(contentsOf: output) == bytes) }
        #expect(try Data(contentsOf: source) == bytes)
        await fixture.clean()
    }

    @Test func originalSaveIsRevokedOnAccountChangeAndClose() async throws {
        let (fixture, source) = try await previewWithoutMediaServices()
        let original = try Data(contentsOf: source)
        let folder = fixture.model.destinationDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fixture.model.saveOriginal()
        NotificationCenter.default.post(name: .authDidLogout, object: nil)
        await fixture.model.pendingTask?.value
        #expect(!fixture.model.canSaveOriginal && fixture.model.originalSavedURL == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try Data(contentsOf: source) == original)

        fixture.model.cancel(keepRecording: true); await fixture.model.pendingTask?.value
        fixture.model.recover(source); await fixture.model.pendingTask?.value
        try await SettingsBehaviorTestSupport.wait { fixture.model.canSaveOriginal }
        fixture.model.saveOriginal()
        fixture.model.cancel(keepRecording: true)
        await fixture.model.pendingTask?.value
        #expect(fixture.model.state == .idle)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try Data(contentsOf: source) == original)

        fixture.model.recover(source); await fixture.model.pendingTask?.value
        try await SettingsBehaviorTestSupport.wait { fixture.model.canSaveOriginal }
        fixture.model.cancel(); await fixture.model.pendingTask?.value
        #expect(!FileManager.default.fileExists(atPath: source.path))
        await fixture.clean()
    }

    @Test func originalCheckRejectsTruncationAndReplacement() async throws {
        let (fixture, source) = try await previewWithoutMediaServices()
        let original = try Data(contentsOf: source)
        let probe = fixture.root.appendingPathComponent("probe.mov")
        for bad in [Data(), Data(repeating: 0, count: 128), original.dropLast()] {
            try bad.write(to: probe)
            await #expect(throws: (any Error).self) {
                let candidate = try ClipboardPlaybackSource(probe)
                try await ScreenRecordingPublication.validateOriginal(candidate)
            }
        }
        try original.write(to: source, options: .atomic)
        fixture.model.saveOriginal(); await fixture.model.pendingTask?.value
        #expect(fixture.model.originalSavedURL == nil && fixture.model.error == L("recording.originalSaveFailed"))
        #expect(try Data(contentsOf: source) == original)
        await fixture.clean()
    }

    @Test func reloadRetriesFailedTimelineAndKeepsTrimSpeedAndTrackChoices() async throws {
        let fixture = fixture(), timeline = RecordingPreviewAttempts(failures: 1)
        fixture.model.loadTimeline = { _ in
            try timeline.next()
            return .init(tracks: [[0.2, 0.4]], size: CGSize(width: 640, height: 360), fps: 30,
                         fileBytes: 100_000, audio: .available)
        }
        await preview(fixture)
        try await SettingsBehaviorTestSupport.wait { fixture.model.media.audio == .unavailable }
        fixture.model.trimStart = 0.2; fixture.model.trimEnd = 1.5
        fixture.model.edit.rate = 2
        fixture.model.edit.tracks = [.init(id: 0, kind: .other, waveform: [], included: false, volume: 0.3)]
        fixture.model.reloadPreviewPlayback(); await fixture.model.pendingTask?.value
        try await SettingsBehaviorTestSupport.wait { fixture.model.media.audio == .available }
        #expect(timeline.calls == 2)
        #expect(fixture.model.trimStart == 0.2 && fixture.model.trimEnd == 1.5 && fixture.model.edit.rate == 2)
        #expect(fixture.model.edit.tracks.first?.included == false)
        #expect(fixture.model.edit.tracks.first?.volume == 0.3)
        #expect(fixture.model.edit.tracks.first?.waveform == [0.2, 0.4])
        #expect(!fixture.model.isPlaying && fixture.engine.starts == 1)
        await fixture.clean()
    }

}
