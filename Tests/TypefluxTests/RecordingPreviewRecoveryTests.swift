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

    @Test func screenshotProcessStartsPlaybackAndReadsFinishedMovie() async throws {
        let pool = ClipboardPlaybackPool(requiresLifecycle: true)
        let run: ClipboardPlaybackProcess.Runner = { request, cancelled in
            var request = request; request.timeout = 10
            return try ManagedProcess().runBlocking(request, isCancelled: cancelled)
        }
        let playback = ClipboardAudioPlayback(video: true, open: { url in
            try await ClipboardPlaybackProcess.open(url, video: true, recording: true, pool: pool, run: run)
        })
        let fixture = ScreenRecordingCoordinatorTests.Fixture(playback: playback)
        let module = PlaybackModule(pool: pool, healthDirectory: fixture.root)
        // Match DI's production filtering and startup; a standalone, unrestricted test pool hid this regression.
        let registry = ModuleRegistry([module.registration].filter { FeatureRole.screenshot.modules.contains($0.id) })
        #expect(FeatureRole.screenshot.modules.contains(.mediaPlayback))
        #expect(await registry.startAll().isEmpty)
        await preview(fixture)
        #expect(fixture.model.state == .preview)
        #expect(fixture.model.playback.isLoaded && fixture.model.playback.image != nil)
        #expect(fixture.model.duration > 0 && fixture.model.canExport)
        #expect(fixture.model.error == nil)
        await fixture.clean(); await registry.shutdown()
        #expect(pool.activeCount == 0)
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

    private static func makeSparseRegionMovie(_ url: URL) async throws {
        let writer = try ScreenRecordingWriter(url: url, size: CGSize(width: 1440, height: 900),
                                                options: ScreenRecordingOptions())
        for (index, offset) in [0.0, 0.24, 3.5, 8.25, 11.9].enumerated() {
            try writer.offer(ScreenRecordingMediaTests.videoSample(at: 80 + offset, width: 960, height: 600,
                gray: UInt8(65 + index * 30)), track: .screen, hostTime: 900 + offset)
            _ = await writer.elapsed(at: 900 + offset)
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await writer.finish(at: 912.47)
    }

    @Test func bundledHelperHandlesSparseRegionMovieAndDegradedEditorCanPublish() async throws {
        let pool = ClipboardPlaybackPool(requiresLifecycle: true)
        // Use the same packaged layout and helper resolution as a production screenshot process.
        let fixtureRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }
        let contents = fixtureRoot.appendingPathComponent("Typeflux Synthetic.app/Contents")
        let helpers = contents.appendingPathComponent("Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let helper = MediaWorker.helperURL(appExecutable: contents.appendingPathComponent("MacOS/Typeflux"))
        try FileManager.default.copyItem(at: MediaWorker.helperURL, to: helper)
        let analysis = MediaWorker(executable: helper, requiresLifecycle: true)
        let export = MediaWorker(executable: helper, requiresLifecycle: true)
        let attempts = RecordingPreviewAttempts(failures: 2)
        let playback = ClipboardAudioPlayback(video: true, open: { url in
            try attempts.next()
            return try await ClipboardPlaybackProcess.open(url, video: true, recording: true, pool: pool, executable: helper)
        })
        let fixture = ScreenRecordingCoordinatorTests.Fixture(playback: playback,
            exporter: ScreenRecordingExporter(encoder: ScreenRecordingEncoder(worker: export)))
        let loader = ScreenRecordingTimelineLoader(worker: analysis)
        fixture.model.loadMetadata = { try await loader.loadMetadata($0) }
        fixture.model.loadTimeline = { try await loader.load($0) }
        let playbackModule = PlaybackModule(pool: pool, healthDirectory: fixtureRoot)
        let timelineModule = MediaExtractionModule(worker: analysis, healthDirectory: fixtureRoot, domain: .recordingTimeline)
        let exportModule = MediaExtractionModule(worker: export, healthDirectory: fixtureRoot, domain: .recordingExport)
        defer { withExtendedLifetime((playbackModule, timelineModule, exportModule)) {} }
        let modules = [playbackModule.registration, timelineModule.registration, exportModule.registration]
        let registry = ModuleRegistry(modules.filter { FeatureRole.screenshot.modules.contains($0.id) })
        #expect(registry.registrations.count == 3)
        #expect(await registry.startAll().isEmpty)
        fixture.engine.movie = Self.makeSparseRegionMovie
        let started = ContinuousClock.now
        fixture.model.show(region: .region(displayID: 1, rect: CGRect(x: 40, y: 60, width: 960, height: 600)))
        await fixture.model.pendingTask?.value
        fixture.model.options.countdown = 0
        fixture.model.start(); await fixture.model.pendingTask?.value
        fixture.model.stop(); await fixture.model.pendingTask?.value
        let source = try #require(fixture.model.sourceURL)
        try await SettingsBehaviorTestSupport.wait {
            fixture.model.canSaveOriginal && fixture.model.canExport && fixture.model.media.size.width > 0
        }
        print("Synthetic region finished and metadata ready: \(started.duration(to: .now))")
        #expect(fixture.model.playback.failed && fixture.model.canExport)
        #expect(abs(fixture.model.duration - 12.47) < 0.05)
        #expect(fixture.model.previewOutputSize == CGSize(width: 1440, height: 900))

        let bytes = try Data(contentsOf: source)
        _ = NSApplication.shared
        let settings = SettingsStore(defaults: UserDefaults(suiteName: fixture.suite)!)
        let presenter = ScreenRecordingWindowController(settings: settings, preview: ScreenRecordingVisualTests.Devices())
        // The old presenter retires its model on deinit. Keep it alive through both reopens.
        defer { withExtendedLifetime(presenter) {} }
        try await saveOriginalAndClose(fixture, using: presenter, source: source, bytes: bytes)
        fixture.model.recover(source); await fixture.model.pendingTask?.value
        try await SettingsBehaviorTestSupport.wait { fixture.model.canExport }
        #expect(fixture.model.playback.failed)
        fixture.model.setTrimStart(1)
        fixture.model.setTrimEnd(5)
        fixture.model.setRate(2)
        fixture.model.options.format = .mp4
        fixture.model.export(); await fixture.model.pendingTask?.value
        let mp4 = try #require(fixture.model.savedURL)
        #expect(mp4.pathExtension == "mp4")
        let asset = AVURLAsset(url: mp4)
        #expect(abs((try await asset.load(.duration).seconds) - 2) < 0.15)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try Data(contentsOf: source) == bytes)
        fixture.model.finishSavedPresentation()
        fixture.model.recover(source); await fixture.model.pendingTask?.value
        #expect(fixture.model.playback.isLoaded && fixture.model.playback.image != nil)

        let damaged = fixtureRoot.appendingPathComponent("bad.mov")
        for invalid in [Data(), Data([1, 2, 3]), bytes.dropLast()] {
            try invalid.write(to: damaged)
            await #expect(throws: MediaFailure.unreadable) { try await loader.loadMetadata(damaged) }
        }
        await fixture.clean()
        await registry.shutdown()
    }

    private func saveOriginalAndClose(_ fixture: ScreenRecordingCoordinatorTests.Fixture,
                                      using presenter: ScreenRecordingWindowController, source: URL, bytes: Data) async throws {
        let destination = fixture.model.destinationDirectory
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        fixture.model.fileName = "Synthetic recording"
        let occupied = destination.appendingPathComponent("Synthetic recording.mov")
        try Data([42]).write(to: occupied)
        fixture.model.outputDirectory = source.deletingLastPathComponent()
        fixture.model.saveOriginal(); await fixture.model.pendingTask?.value
        #expect(fixture.model.error == L("recording.originalSaveFailed"))
        #expect(fixture.model.originalSavedURL == nil)
        fixture.model.outputDirectory = destination
        fixture.model.saveOriginal(); fixture.model.cancelExport()
        await fixture.model.pendingTask?.value
        #expect(fixture.model.originalSavedURL == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == [occupied.lastPathComponent])
        fixture.model.saveOriginal(); await fixture.model.pendingTask?.value
        let saved = try #require(fixture.model.originalSavedURL)
        #expect(saved.lastPathComponent == "Synthetic recording (2).mov")
        #expect(try Data(contentsOf: occupied) == Data([42]))
        #expect(try Data(contentsOf: saved) == bytes)
        #expect(try Data(contentsOf: source) == bytes)

        presenter.show(fixture.model)
        let editor = try #require(presenter.window)
        let content = try #require(editor.contentView)
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try ScreenshotSnapshotSupport.write(#require(bitmap.cgImage), name: "recording-sparse-preview-original-saved")
        #expect(!presenter.windowShouldClose(editor))
        await fixture.model.pendingTask?.value
        presenter.hide()
        #expect(fixture.model.state == .idle)
        #expect(try Data(contentsOf: source) == bytes)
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
        _ = NSApplication.shared
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(attribute)
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(previous ?? false, forAttribute: attribute) }
        try await SettingsBehaviorTestSupport.withWindow(ScreenRecordingPreviewView(model: fixture.model),
                                                         width: 920, height: 632) { _, content in
            try SettingsBehaviorTestSupport.button(L("recording.saveOriginal"), in: content).press()
            await fixture.model.pendingTask?.value
            try await SettingsBehaviorTestSupport.wait { fixture.model.originalSavedURL != nil }
            let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try ScreenshotSnapshotSupport.write(#require(bitmap.cgImage), name: "recording-original-all-helpers-unavailable")
        }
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
        let presenter = ScreenRecordingWindowController(settings: SettingsStore(defaults: UserDefaults(suiteName: fixture.suite)!),
                                                        preview: ScreenRecordingVisualTests.Devices())
        presenter.show(fixture.model)
        let window = try #require(presenter.window)
        fixture.model.saveOriginal()
        #expect(!presenter.windowShouldClose(window))
        await fixture.model.pendingTask?.value
        presenter.hide()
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

    @Test func formatSegmentsAndMoreMenuUseSharedControls() async throws {
        _ = NSApplication.shared
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previousAccessibility = NSApp.accessibilityAttributeValue(attribute)
        let previousLanguage = AppLocalization.shared.language
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        defer {
            NSApp.accessibilitySetValue(previousAccessibility ?? false, forAttribute: attribute)
            AppLocalization.shared.setLanguage(previousLanguage)
        }
        let fixture = fixture()
        fixture.model.loadTimeline = { _ in .init(size: CGSize(width: 640, height: 360), fps: 30, audio: .absent) }
        await preview(fixture)
        for style in InterfaceStyle.allCases {
            for dark in [false, true] {
                try await SettingsBehaviorTestSupport.withWindow(
                    ScreenRecordingPreviewView(model: fixture.model).environment(\.interfaceStyle, style),
                    width: 920, height: 632
                ) { window, content in
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    try await Task.sleep(for: .milliseconds(100))
                    func moreButton(in view: NSView) -> NSPopUpButton? {
                        if let button = view as? NSPopUpButton,
                           button.accessibilityIdentifier() == "recording.preview.more" { return button }
                        return view.subviews.lazy.compactMap { moreButton(in: $0) }.first
                    }
                    let menu = try #require(moreButton(in: content))
                    #expect(menu.frame.size == CGSize(width: 30, height: 30))
                    #expect(menu.itemTitles.contains(L("recording.reloadPreview")))
                    #expect(menu.itemTitles.contains(L("recording.revealOriginal")))
                    #expect(menu.itemArray.dropFirst().allSatisfy { $0.state == .off })
                    for format in ScreenRecordingFormat.allCases {
                        let segment = try #require(SettingsBehaviorTestSupport.elements(in: content).first {
                            $0.value("accessibilityIdentifier") as? String ==
                                "recording.preview.format." + format.rawValue
                        })
                        try segment.press()
                        #expect(fixture.model.options.format == format)
                        #expect(window.frame.contains(segment.frame))
                        try await Task.sleep(for: .milliseconds(240))
                    }
                    let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                    content.cacheDisplay(in: content.bounds, to: bitmap)
                    try ScreenshotSnapshotSupport.write(#require(bitmap.cgImage),
                        name: "recording-preview-controls-\(style.rawValue)-\(dark ? "dark" : "light")")
                }
            }
        }
        await fixture.clean()
    }

    @Test func failedPreviewShowsOneMessageAboveRecoveryActions() async throws {
        _ = NSApplication.shared
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(attribute)
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(previous ?? false, forAttribute: attribute) }
        let fixture = fixture(failures: 1)
        await preview(fixture)
        try await SettingsBehaviorTestSupport.withWindow(ScreenRecordingPreviewView(model: fixture.model),
                                                         width: 920, height: 632) { _, content in
            let nodes = SettingsBehaviorTestSupport.elements(in: content)
            let messages = nodes.filter {
                $0.role == NSAccessibility.Role.staticText.rawValue && $0.text == L("recording.previewUnavailable")
            }
            #expect(messages.count == 1)
            let reload = try SettingsBehaviorTestSupport.button(L("recording.reloadPreview"), in: content)
            let message = try #require(messages.first)
            #expect(message.frame.minY > reload.frame.maxY)
            let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try ScreenshotSnapshotSupport.write(#require(bitmap.cgImage), name: "recording-preview-recovery")
        }
        await fixture.clean()
    }
}
