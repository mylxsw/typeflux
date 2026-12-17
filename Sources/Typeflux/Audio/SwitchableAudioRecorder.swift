import AVFoundation
import Foundation

/// Chooses once per recording so settings changes cannot route stop() to another input.
final class SwitchableAudioRecorder: AudioRecorder {
    private let lock = NSLock()
    private let useCoreAudio: () -> Bool
    private let makeCoreAudio: () -> AudioRecorder
    private let makeLegacy: () -> AudioRecorder
    private var coreAudio: AudioRecorder?
    private var legacy: AudioRecorder?
    private let makeInputSelection: () -> RecordingInputSelection?
    private var retryLegacyAfterTimeout = false
    private var active: AudioRecorder?

    convenience init(settingsStore: SettingsStore, audioDeviceManager: AudioDeviceManaging) {
        self.init(
            useCoreAudio: {
                Self.usesCoreAudio(
                    instantVoiceInputEnabled: InstantVoiceInputPolicy.isEffective(
                        settings: settingsStore, devices: audioDeviceManager
                    ),
                    override: ProcessInfo.processInfo.environment["TYPEFLUX_AUDIO_CAPTURE"]
                )
            },
            makeCoreAudio: {
                CoreAudioRecorder(settingsStore: settingsStore, audioDeviceManager: audioDeviceManager)
            },
            makeLegacy: {
                AVFoundationAudioRecorder(settingsStore: settingsStore, audioDeviceManager: audioDeviceManager)
            },
            makeInputSelection: {
                RecordingInputSelection(settings: settingsStore, devices: audioDeviceManager) {
                    AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                }
            }
        )
    }

    static func usesCoreAudio(instantVoiceInputEnabled _: Bool, override: String?) -> Bool {
        override != "legacy"
    }

    init(
        useCoreAudio: @escaping () -> Bool, makeCoreAudio: @escaping () -> AudioRecorder,
        makeLegacy: @escaping () -> AudioRecorder,
        makeInputSelection: @escaping () -> RecordingInputSelection? = { nil }
    ) {
        self.useCoreAudio = useCoreAudio
        self.makeCoreAudio = makeCoreAudio
        self.makeLegacy = makeLegacy
        self.makeInputSelection = makeInputSelection
        if useCoreAudio() {
            coreAudio = makeCoreAudio()
        } else {
            legacy = makeLegacy()
        }
    }

    func start(
        levelHandler: @escaping (Float) -> Void,
        audioBufferHandler: ((AVAudioPCMBuffer) -> Void)?
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        guard active == nil else { throw NSError(domain: "AudioRecorder", code: 1) }
        let inputSelection = makeInputSelection()
        if useCoreAudio(), !retryLegacyAfterTimeout {
            // Releasing legacy also releases its optional warm microphone.
            legacy = nil
            let recorder = coreAudio ?? makeCoreAudio()
            coreAudio = recorder
            do {
                try recorder.start(
                    levelHandler: levelHandler, audioBufferHandler: audioBufferHandler, inputSelection: inputSelection
                )
                active = recorder
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch AVFoundationAudioRecorder.RecorderError.inputStartupTimedOut {
                // The HAL driver may still be returning from start. Its recorder
                // owns cleanup and serializes a later attempt on the same queue.
                throw AVFoundationAudioRecorder.RecorderError.inputStartupTimedOut
            } catch {
                coreAudio = nil
                NetworkDebugLogger.logMessage("[Audio Recorder] Core Audio startup failed; trying compatible capture.")
            }
        } else {
            coreAudio = nil
        }
        let recorder = legacy ?? makeLegacy()
        legacy = recorder
        do {
            try recorder.start(
                levelHandler: levelHandler, audioBufferHandler: audioBufferHandler, inputSelection: inputSelection
            )
            retryLegacyAfterTimeout = false
            active = recorder
        } catch AVFoundationAudioRecorder.RecorderError.inputStartupTimedOut {
            // A later start must go through the same serial startup queue while cleanup is pending.
            retryLegacyAfterTimeout = true
            throw AVFoundationAudioRecorder.RecorderError.inputStartupTimedOut
        } catch {
            retryLegacyAfterTimeout = false
            throw error
        }
    }

    var activeInputIsBluetooth: Bool {
        lock.withLock { active?.activeInputIsBluetooth ?? false }
    }

    func stop() throws -> AudioFile {
        lock.lock()
        defer { lock.unlock() }
        guard let recorder = active else { throw NSError(domain: "AudioRecorder", code: 1) }
        defer { active = nil }
        return try recorder.stop()
    }
}
