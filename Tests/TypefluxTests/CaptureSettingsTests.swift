import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// Launcher › Screenshots & Recording: the model behind it, and the pane rendered in the settings window.
@Suite("Capture settings", .serialized, .exclusiveUIState)
@MainActor
struct CaptureSettingsTests {
    private func makeSettings() -> SettingsStore {
        let defaults = UserDefaults(suiteName: "capture-settings-\(UUID().uuidString)")!
        return SettingsStore(defaults: defaults)
    }

    @Test func screenshotFolderCanBeChangedAndReset() {
        let settings = makeSettings()
        let model = CaptureSettingsModel(settings: settings)
        #expect(model.screenshotDirectoryIsDefault)
        #expect(model.screenshotDirectory == SettingsStore.defaultScreenshotSaveDirectory)

        model.setScreenshotDirectory(URL(fileURLWithPath: "/tmp/Shots", isDirectory: true))
        #expect(settings.screenshotSaveDirectory.path == "/tmp/Shots")
        #expect(model.screenshotDirectory.path == "/tmp/Shots")
        #expect(!model.screenshotDirectoryIsDefault)

        model.resetScreenshotDirectory()
        #expect(model.screenshotDirectoryIsDefault)
        #expect(settings.defaults.string(forKey: "screenshot.saveDirectory") == "")
    }

    @Test func recordingFolderFollowsScreenshotsUntilOneIsPicked() {
        let settings = makeSettings()
        let model = CaptureSettingsModel(settings: settings)
        model.setScreenshotDirectory(URL(fileURLWithPath: "/tmp/Shots", isDirectory: true))
        #expect(model.customRecordingDirectory == nil)
        #expect(model.recordingDirectory.path == "/tmp/Shots", "follows the screenshot folder")

        model.setRecordingDirectory(URL(fileURLWithPath: "/tmp/Movies/", isDirectory: true))
        #expect(model.recordingDirectory.path == "/tmp/Movies")
        #expect(settings.defaults.string(forKey: CaptureSettingsModel.recordingDirectoryKey) == "/tmp/Movies")
        #expect(CaptureSettingsModel(settings: settings).customRecordingDirectory?.path == "/tmp/Movies")

        model.setRecordingDirectory(URL(fileURLWithPath: "/tmp/Shots", isDirectory: true))
        #expect(model.customRecordingDirectory == nil, "picking the screenshot folder follows it")
        model.setRecordingDirectory(URL(fileURLWithPath: "/tmp/Movies", isDirectory: true))
        model.setRecordingDirectory(nil)
        #expect(settings.defaults.object(forKey: CaptureSettingsModel.recordingDirectoryKey) == nil)
        #expect(model.recordingDirectory.path == "/tmp/Shots")
    }

    @Test func recordingDefaultsAreWhatTheRecorderLoads() {
        let settings = makeSettings()
        var stored = ScreenRecordingOptions()
        stored.format = .gif
        stored.microphone = true
        stored.save(to: settings.defaults)
        let model = CaptureSettingsModel(settings: settings)
        #expect(model.recording == stored)

        model.updateRecording { $0.maxDimension = 2560 }
        model.updateRecording { $0.framesPerSecond = 60 }
        model.updateRecording { $0.countdown = 0 }
        model.updateRecording { $0.showsCursor = false }
        let loaded = ScreenRecordingOptions.load(from: settings.defaults)
        #expect(loaded.maxDimension == 2560 && loaded.framesPerSecond == 60)
        #expect(loaded.countdown == 0 && !loaded.showsCursor)
        #expect(loaded.format == .gif && loaded.microphone, "options set in the recorder are kept")
        #expect(model.recording == loaded)
    }

}
