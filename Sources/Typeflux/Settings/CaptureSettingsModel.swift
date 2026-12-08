import Foundation

/// Launcher › Screenshots & Recording: where captures go and how a recording starts.
@MainActor
final class CaptureSettingsModel: ObservableObject {
    /// The folder a recording saves into when the user picked one; `nil` uses the screenshot folder.
    nonisolated static let recordingDirectoryKey = "screenshot.recording.directory"
    nonisolated static let qualities = [1280, 1920, 2560, 3840]
    nonisolated static let frameRates = [24, 30, 60]
    nonisolated static let countdowns = [0, 3, 5, 10]

    private let settings: SettingsStore
    @Published private(set) var screenshotDirectory: URL
    @Published private(set) var customRecordingDirectory: URL?
    @Published private(set) var recording: ScreenRecordingOptions

    init(settings: SettingsStore) {
        self.settings = settings
        screenshotDirectory = settings.screenshotSaveDirectory
        customRecordingDirectory = Self.recordingDirectory(in: settings.defaults)
        recording = .load(from: settings.defaults)
    }

    var recordingDirectory: URL {
        customRecordingDirectory ?? screenshotDirectory
    }

    var screenshotDirectoryIsDefault: Bool {
        screenshotDirectory.standardizedFileURL == SettingsStore.defaultScreenshotSaveDirectory.standardizedFileURL
    }

    func setScreenshotDirectory(_ url: URL) {
        settings.screenshotSaveDirectory = url
        screenshotDirectory = settings.screenshotSaveDirectory
    }

    func resetScreenshotDirectory() {
        setScreenshotDirectory(SettingsStore.defaultScreenshotSaveDirectory)
    }

    /// Picking the screenshot folder itself is the same as following it.
    func setRecordingDirectory(_ url: URL?) {
        if let url, url.standardizedFileURL != screenshotDirectory.standardizedFileURL {
            settings.defaults.set(url.standardizedFileURL.path, forKey: Self.recordingDirectoryKey)
        } else {
            settings.defaults.removeObject(forKey: Self.recordingDirectoryKey)
        }
        customRecordingDirectory = Self.recordingDirectory(in: settings.defaults)
    }

    /// Changes one recording default; the recorder reads them when it opens and keeps what is changed there.
    func updateRecording(_ change: (inout ScreenRecordingOptions) -> Void) {
        var options = ScreenRecordingOptions.load(from: settings.defaults)
        change(&options)
        options.save(to: settings.defaults)
        recording = options
    }

    private static func recordingDirectory(in defaults: UserDefaults) -> URL? {
        guard let path = defaults.string(forKey: recordingDirectoryKey), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
