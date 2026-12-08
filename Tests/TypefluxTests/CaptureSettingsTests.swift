import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// Launcher › Screenshots & Recording: the model behind it, and the pane rendered in the settings window.
/// Set `TYPEFLUX_LAUNCHER_SNAPSHOTS=<dir>` to keep the PNGs.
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

    @Test func paneRendersInTheSettingsWindow() async throws {
        try await SettingsBehaviorTestSupport.withFixture { settings in
            settings.interfaceStyle = .classic
            var custom = ScreenRecordingOptions()
            custom.framesPerSecond = 48
            custom.save(to: settings.defaults)
            let hosts = ImageHostSettingsStore(defaults: settings.defaults, secrets: InMemoryImageHostSecrets())
            hosts.update { value in
                var blog = ImageHost(name: "Blog images", provider: .r2,
                                     endpoint: "https://8f2c1a.r2.cloudflarestorage.com", bucket: "blog-assets",
                                     accessKeyID: "AKIAEXAMPLE", linkKind: .public)
                blog.customDomain = "https://img.example.com"
                value.save(blog)
                value.defaultHostID = blog.id
                value.save(ImageHost(name: "Local MinIO", provider: .minio, endpoint: "http://127.0.0.1:9000",
                                     bucket: "shots", accessKeyID: "minio"))
            }
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("capture-render-\(UUID().uuidString)")
            let history = FileHistoryStore(baseDir: root.appendingPathComponent("h"))
            defer { try? FileManager.default.removeItem(at: root) }
            for language in [AppLanguage.simplifiedChinese, .english] {
                settings.appLanguage = language
                AppLocalization.shared.setLanguage(language)
                for dark in [false, true] {
                    settings.appearanceMode = dark ? .dark : .light
                    let model = StudioViewModel(settingsStore: settings,
                                                historyStore: history,
                                                initialSection: .launcher, localModelManager: FixtureLocalModels())
                    model.navigate(to: .launcher)
                    let name = "launcher-capture-\(language.rawValue)-\(dark ? "dark" : "light")"
                    try await render(StudioView(viewModel: model, launcherPane: .capture), dark: dark,
                                     name: name) { window in
                        for key in ["launcher.pane.capture", "settings.shortcuts.screenshot.saveLocation.title",
                                    "capture.settings.recording", "capture.recording.sameAsScreenshots",
                                    "imageHost.settings.title"] {
                            #expect(SettingsBehaviorTestSupport.contains(L(key), in: window), "\(key)")
                        }
                        #expect(SettingsBehaviorTestSupport.contains("Blog images", in: window))
                        #expect(SettingsBehaviorTestSupport.contains("48", in: window), "a value set elsewhere stays")
                    }
                }
            }
        }
    }

    private func render(_ view: some View, dark: Bool, name: String,
                        check: (NSWindow) throws -> Void) async throws {
        let size = NSSize(width: 1100, height: 1180)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -12000, y: -12000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(500))
        hosting.layoutSubtreeIfNeeded()
        try check(window)
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(data.count > 20000, "\(name) rendered blank")
        if let directory = ProcessInfo.processInfo.environment["TYPEFLUX_LAUNCHER_SNAPSHOTS"] {
            let url = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try data.write(to: url.appendingPathComponent("\(name).png"))
        }
    }
}
