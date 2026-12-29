import AppKit
import AVFoundation
import Foundation
import ImageIO
import Testing
import TypefluxMediaProtocol
import TypefluxMediaRuntime
@testable import Typeflux

@Suite("Screen recording speed and audio tracks", .exclusiveUIState)
@MainActor
struct ScreenRecordingSpeedAndTracksTests {
    // MARK: Protocol

    @Test func `export requests bound speed and track volumes and keep older requests decodable`() throws {
        try MediaRecordingExport(format: .mp4, start: 0, end: 10, rate: 4, volumes: [1, 0]).validate()
        try MediaRecordingExport(format: .gif, start: 0, end: 60, rate: 2).validate()
        for request in [
            MediaRecordingExport(format: .mp4, start: 0, end: 10, rate: 0.25),
            MediaRecordingExport(format: .mp4, start: 0, end: 10, rate: 5),
            MediaRecordingExport(format: .mp4, start: 0, end: 10, rate: .nan),
            MediaRecordingExport(format: .mp4, start: 0, end: 10, volumes: [1.5]),
            MediaRecordingExport(format: .mp4, start: 0, end: 10, volumes: [-0.1]),
            MediaRecordingExport(format: .mp4, start: 0, end: 10, volumes: [.nan]),
            MediaRecordingExport(format: .mp4, start: 0, end: 10, volumes: Array(repeating: 1, count: 9)),
            MediaRecordingExport(format: .gif, start: 0, end: 60, rate: 1.5)
        ] {
            #expect(throws: MediaFailure.invalidProtocol) { try request.validate() }
        }
        let request = MediaRecordingExport(format: .gif, start: 1, end: 41, rate: 2, volumes: [0.5])
        #expect(request.outputDuration == 20)
        #expect(try JSONDecoder().decode(MediaRecordingExport.self, from: JSONEncoder().encode(request)) == request)
        let legacy = #"{"version":1,"id":"\#(UUID().uuidString)","format":"mp4","start":0,"end":2}"#
        let decoded = try JSONDecoder().decode(MediaRecordingExport.self, from: Data(legacy.utf8))
        #expect(decoded.rate == 1 && decoded.volumes == nil)
        #expect(try JSONEncoder().encode(MediaRecordingExport(format: .mp4, start: 0, end: 1, rate: 1.25,
                                                               volumes: Array(repeating: 0.75, count: 8))).count <= 1024)
    }

    @Test func `playback mix is a dedicated validated command`() throws {
        let id = UUID(), mix = MediaPlaybackMix(rate: 2, volumes: [1, 0])
        try MediaPlaybackMessage(id: id, sequence: 1, kind: .mix, mix: mix).validate()
        try MediaPlaybackMessage(id: id, sequence: 1, kind: .mix, mix: .init(rate: 0.5, volumes: [])).validate()
        for message in [
            MediaPlaybackMessage(id: id, sequence: 1, kind: .mix),
            MediaPlaybackMessage(id: id, sequence: 1, kind: .play, mix: mix),
            MediaPlaybackMessage(id: id, sequence: 1, kind: .mix, mix: .init(rate: 8, volumes: [])),
            MediaPlaybackMessage(id: id, sequence: 1, kind: .mix, mix: .init(rate: 1, volumes: [2])),
            MediaPlaybackMessage(id: id, sequence: 1, kind: .mix, mix: .init(rate: 1, volumes: Array(repeating: 1, count: 9)))
        ] {
            #expect(throws: MediaFailure.invalidProtocol) { try message.validate() }
        }
        let encoded = try JSONEncoder().encode(MediaPlaybackMessage(id: id, sequence: 1, kind: .mix,
            mix: .init(rate: 0.75, volumes: Array(repeating: 0.33, count: 8))))
        #expect(encoded.count <= MediaPlaybackMessage.maximumBytes)
    }

    @Test func `timeline track waveforms are bounded and only sent with available audio`() throws {
        let rasters = Array(repeating: MediaRaster(width: 200, height: 120), count: 10)
        let peaks = [Float](repeating: 0.5, count: 160)
        try MediaRecordingTimeline(duration: 2, width: 100, height: 80, fps: 30, rasters: rasters,
                                   audio: .available, waveform: peaks, tracks: [peaks, peaks]).validate()
        try MediaRecordingTimeline(duration: 2, width: 100, height: 80, fps: 30, rasters: rasters,
                                   audio: .available, waveform: peaks).validate()
        for timeline in [
            MediaRecordingTimeline(duration: 2, width: 100, height: 80, fps: 30, rasters: rasters,
                                   audio: .absent, tracks: [peaks]),
            MediaRecordingTimeline(duration: 2, width: 100, height: 80, fps: 30, rasters: rasters,
                                   audio: .available, waveform: peaks, tracks: [Array(peaks.prefix(10))]),
            MediaRecordingTimeline(duration: 2, width: 100, height: 80, fps: 30, rasters: rasters,
                                   audio: .available, waveform: peaks, tracks: [peaks.map { _ in 2 }]),
            MediaRecordingTimeline(duration: 2, width: 100, height: 80, fps: 30, rasters: rasters,
                                   audio: .available, waveform: peaks, tracks: Array(repeating: peaks, count: 9))
        ] {
            #expect(throws: MediaFailure.invalidProtocol) { try timeline.validate() }
        }
    }

    // MARK: Edit model

    @Test func `edit model maps volumes speed presets and GIF fitting`() throws {
        var edit = ScreenRecordingEdit()
        #expect(edit.isDefault && edit.volumes == nil && edit.playbackMix == MediaPlaybackMix(rate: 1, volumes: []))
        edit.tracks = [.init(id: 0, kind: .systemAudio, waveform: []), .init(id: 1, kind: .microphone, waveform: [])]
        edit.tracks[1].included = false
        edit.tracks[0].volume = 0.4
        #expect(edit.volumes == [0.4, 0])
        #expect(edit.includedTracks.map(\.id) == [0])
        #expect(!edit.isDefault)
        edit.rate = 2
        #expect(edit.outputDuration(48) == 24)
        #expect(edit.gifSourceEnd(from: 5) == 65)
        #expect(edit.playbackMix == MediaPlaybackMix(rate: 2, volumes: [0.4, 0]))
        edit.rate = 1
        #expect(edit.fittingGIFRate(selection: 48) == 2)
        #expect(edit.fittingGIFRate(selection: 30) == 1.25)
        #expect(edit.fittingGIFRate(selection: 200) == nil)
        #expect(ScreenRecordingEdit.rateTitle(1) == "1×")
        #expect(ScreenRecordingEdit.rateTitle(0.75) == "0.75×")
        #expect(ScreenRecordingEdit.rateTitle(1.5) == "1.5×")
    }

    @Test func `track kinds follow the writer order and fall back to numbers`() {
        AppLocalization.shared.setLanguage(.english)
        var options = ScreenRecordingOptions()
        options.systemAudio = true; options.microphone = true
        let both = ScreenRecordingAudioTrack.tracks(waveforms: [[0.1], [0.2]], options: options)
        #expect(both.map(\.kind) == [.systemAudio, .microphone])
        #expect(both.map(\.title) == [L("recording.systemAudio"), L("recording.microphone")])
        options.systemAudio = false
        #expect(ScreenRecordingAudioTrack.tracks(waveforms: [[0.1]], options: options).map(\.kind) == [.microphone])
        let mismatch = ScreenRecordingAudioTrack.tracks(waveforms: [[0.1], [0.2]], options: options)
        #expect(mismatch.map(\.kind) == [.other, .other])
        #expect(mismatch[1].title == L("recording.trackNumber", 2))
        options.format = .gif
        #expect(ScreenRecordingAudioTrack.tracks(waveforms: [[0.1]], options: options).map(\.kind) == [.other])
    }

    @Test func `trim validation measures GIF length after the speed change`() {
        #expect(throws: Never.self) {
            try ScreenRecordingTrim(start: 0, end: 60, rate: 2).validated(duration: 90, format: .gif)
        }
        #expect(throws: ScreenRecordingFailure.invalidRange) {
            try ScreenRecordingTrim(start: 0, end: 60, rate: 1.5).validated(duration: 90, format: .gif)
        }
        #expect(throws: ScreenRecordingFailure.invalidRange) {
            try ScreenRecordingTrim(start: 0, end: 10, rate: 0).validated(duration: 90, format: .mp4)
        }
    }

    @Test func `destination folders list the current folder once and first`() {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0].standardizedFileURL
        let custom = URL(fileURLWithPath: "/tmp/typeflux-folder-test", isDirectory: true)
        let folders = ScreenRecordingLayout.destinationFolders(current: custom)
        #expect(folders.first == custom.standardizedFileURL)
        #expect(folders.contains(desktop))
        #expect(Set(folders).count == folders.count)
        #expect(ScreenRecordingLayout.destinationFolders(current: desktop).filter { $0 == desktop }.count == 1)
    }

    @Test func `timeline ruler steps keep labels apart`() {
        #expect(ScreenRecordingTimelineView.rulerStep(width: 900, duration: 4.6) == 0.5)
        #expect(ScreenRecordingTimelineView.rulerStep(width: 900, duration: 48) == 5)
        #expect(ScreenRecordingTimelineView.rulerStep(width: 900, duration: 7200) == 600)
        #expect(ScreenRecordingTimelineView.rulerStep(width: 0, duration: 10) == 1)
    }

    // MARK: Coordinator

    @Test func `a new recording resets speed and track choices`() async throws {
        let fixture = ScreenRecordingCoordinatorTests.Fixture()
        await fixture.recording()
        fixture.model.stop(); await fixture.model.pendingTask?.value
        fixture.model.setRate(2)
        let source = try #require(fixture.model.sourceURL)
        fixture.model.reloadPreviewPlayback(); await fixture.model.pendingTask?.value
        #expect(fixture.model.edit.rate == 2 && fixture.model.playback.mix?.rate == 2)
        fixture.model.cancel(); await fixture.model.pendingTask?.value
        await fixture.recording()
        fixture.model.stop(); await fixture.model.pendingTask?.value
        #expect(fixture.model.sourceURL != source)
        #expect(fixture.model.edit == ScreenRecordingEdit() && fixture.model.playback.mix == nil)
        await fixture.clean()
    }
}
