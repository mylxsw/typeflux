import AppKit
import SwiftUI

/// Launcher › Screenshots & Recording: save locations, recording defaults and image hosts.
@MainActor
struct CaptureSettingsView: View {
    let settings: SettingsStore
    @StateObject private var model: CaptureSettingsModel

    init(settings: SettingsStore) {
        self.settings = settings
        _model = StateObject(wrappedValue: CaptureSettingsModel(settings: settings))
    }

    var body: some View {
        TFFormSection(title: L("settings.general.screenshot.title"), identifier: "capture.screenshot") {
            TFFormRow(title: L("settings.shortcuts.screenshot.saveLocation.title"),
                      valueText: model.screenshotDirectory.path, valueLineLimit: 1) {
                if !model.screenshotDirectoryIsDefault {
                    TFButton(title: L("settings.shortcuts.screenshot.saveLocation.reset"), kind: .link) {
                        model.resetScreenshotDirectory()
                    }
                }
                TFButton(title: L("settings.shortcuts.screenshot.saveLocation.choose")) {
                    Self.chooseFolder(from: model.screenshotDirectory).map(model.setScreenshotDirectory)
                }
                .accessibilityIdentifier("capture.screenshot.choose")
            }
        }
        TFFormSection(title: L("capture.settings.recording"), identifier: "capture.recording") {
            recordingDirectoryRow
            TFDivider.form
            TFFormRow(title: L("recording.quality")) {
                TFSegmentedControl(options: qualityOptions,
                                   selection: recordingBinding(\.maxDimension),
                                   identifier: { "capture.recording.quality.\($0)" })
            }
            TFDivider.form
            TFFormRow(title: L("recording.fps")) {
                TFSegmentedControl(options: frameRateOptions, selection: recordingBinding(\.framesPerSecond))
            }
            TFDivider.form
            TFFormRow(title: L("recording.delay")) {
                TFSegmentedControl(options: countdownOptions, selection: recordingBinding(\.countdown))
            }
            TFDivider.form
            TFFormRow(title: L("recording.cursor")) {
                TFSwitch(title: L("recording.cursor"), isOn: recordingBinding(\.showsCursor))
            }
        }
        ImageHostSettingsSection(store: ImageHostSettingsStore(defaults: settings.defaults))
    }

    private var recordingDirectoryRow: some View {
        TFFormRow(title: L("recording.destination"),
                  valueText: model.customRecordingDirectory?.path ?? L("capture.recording.sameAsScreenshots"),
                  valueLineLimit: 1) {
            if model.customRecordingDirectory != nil {
                TFButton(title: L("capture.recording.sameAsScreenshots"), kind: .link) {
                    model.setRecordingDirectory(nil)
                }
            }
            TFButton(title: L("settings.shortcuts.screenshot.saveLocation.choose")) {
                Self.chooseFolder(from: model.recordingDirectory).map(model.setRecordingDirectory)
            }
            .accessibilityIdentifier("capture.recording.choose")
        }
    }

    private var qualityOptions: [TFOption<Int>] {
        let names = [1280: "720p", 1920: "1080p", 2560: "1440p", 3840: "4K"]
        return options(CaptureSettingsModel.qualities, current: model.recording.maxDimension).map {
            TFOption($0.value, names[$0.value] ?? $0.title)
        }
    }

    private var frameRateOptions: [TFOption<Int>] {
        options(CaptureSettingsModel.frameRates, current: model.recording.framesPerSecond)
    }

    private var countdownOptions: [TFOption<Int>] {
        options(CaptureSettingsModel.countdowns, current: model.recording.countdown).map {
            TFOption($0.value, $0.value == 0 ? L("recording.noDelay") : L("recording.seconds", $0.value))
        }
    }

    /// The offered values, plus the current one when it was set elsewhere to something not offered.
    private func options(_ values: [Int], current: Int) -> [TFOption<Int>] {
        (values.contains(current) ? values : [current] + values).map { TFOption($0, String($0)) }
    }

    private func recordingBinding<Value>(_ keyPath: WritableKeyPath<ScreenRecordingOptions, Value>) -> Binding<Value> {
        Binding(get: { model.recording[keyPath: keyPath] },
                set: { value in model.updateRecording { $0[keyPath: keyPath] = value } })
    }

    private static func chooseFolder(from directory: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        panel.prompt = L("settings.shortcuts.screenshot.saveLocation.choose")
        return panel.runModal() == .OK ? panel.url : nil
    }
}
