import AVFoundation
import AudioToolbox
@testable import Typeflux
import XCTest

final class AVFoundationAudioRecorderTests: XCTestCase {
    func testRecordingStartupBufferRelayPreservesPrefixAndOrdering() throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ))
        let first = try makeTestBuffer(format: format, frameLength: 160, amplitude: 0.1)
        let second = try makeTestBuffer(format: format, frameLength: 160, amplitude: 0.2)
        let third = try makeTestBuffer(format: format, frameLength: 160, amplitude: 0.3)
        let relay = RecordingStartupAudioBufferRelay()
        var amplitudes: [Float] = []

        relay.append(first)
        relay.append(second)
        relay.activate { buffer in
            amplitudes.append(buffer.floatChannelData?[0][0] ?? 0)
        }
        relay.append(third)

        XCTAssertEqual(amplitudes.count, 3)
        XCTAssertEqual(amplitudes[0], 0.1, accuracy: 0.001)
        XCTAssertEqual(amplitudes[1], 0.2, accuracy: 0.001)
        XCTAssertEqual(amplitudes[2], 0.3, accuracy: 0.001)
    }

    func testRecordingStartupBufferRelayDropsBufferedAudioAfterCancellation() throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ))
        let buffer = try makeTestBuffer(format: format, frameLength: 160, amplitude: 0.25)
        let relay = RecordingStartupAudioBufferRelay()
        var deliveryCount = 0

        relay.append(buffer)
        relay.cancel()
        relay.activate { _ in deliveryCount += 1 }
        relay.append(buffer)

        XCTAssertEqual(deliveryCount, 0)
    }

    func testRecordingStartupBufferRelayPreservesFirstBufferArrivalTime() throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ))
        let buffer = try makeTestBuffer(format: format, frameLength: 160)
        let receivedAt = Date(timeIntervalSince1970: 1234)
        let relay = RecordingStartupAudioBufferRelay()

        relay.append(buffer, receivedAt: receivedAt)
        relay.append(buffer, receivedAt: receivedAt.addingTimeInterval(1))

        XCTAssertEqual(relay.firstBufferReceivedAt, receivedAt)
    }

    func testRecordingStartupBufferRelayKeepsOnlyTheConfiguredPreRollTail() throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ))
        let relay = RecordingStartupAudioBufferRelay(maximumBufferedDuration: 0.25)
        var amplitudes: [Float] = []

        for amplitude: Float in [0.1, 0.2, 0.3, 0.4] {
            relay.append(try makeTestBuffer(
                format: format,
                frameLength: 1600,
                amplitude: amplitude
            ))
        }
        relay.activate { buffer in
            amplitudes.append(buffer.floatChannelData?[0][0] ?? 0)
        }

        XCTAssertEqual(amplitudes.count, 2)
        XCTAssertEqual(amplitudes[0], 0.3, accuracy: 0.001)
        XCTAssertEqual(amplitudes[1], 0.4, accuracy: 0.001)
    }

    func testRecordingStartupBufferRelaySignalsWhenInstantCaptureIsArmed() throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ))
        let relay = RecordingStartupAudioBufferRelay(maximumBufferedDuration: 0.5)

        XCTAssertFalse(relay.waitForFirstBuffer(timeout: .milliseconds(0)))
        relay.append(try makeTestBuffer(format: format, frameLength: 160))
        XCTAssertTrue(relay.waitForFirstBuffer(timeout: .milliseconds(0)))
    }

    func testRecordingStartupBufferRelayDropsStalePreRollWhenWarmEngineStopped() throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ))
        let relay = RecordingStartupAudioBufferRelay(maximumBufferedDuration: 0.5)
        let staleBuffer = try makeTestBuffer(format: format, frameLength: 160, amplitude: 0.1)
        let freshBuffer = try makeTestBuffer(format: format, frameLength: 160, amplitude: 0.4)
        var amplitudes: [Float] = []

        relay.append(staleBuffer)
        relay.discardBufferedAudio()
        relay.append(freshBuffer)
        relay.activate { buffer in
            amplitudes.append(buffer.floatChannelData?[0][0] ?? 0)
        }

        XCTAssertEqual(amplitudes.count, 1)
        XCTAssertEqual(amplitudes[0], 0.4, accuracy: 0.001)
    }

    func testWarmPreRollRequiresRecentCallbacksAndAcceptsSilence() throws {
        let relay = RecordingStartupAudioBufferRelay(maximumBufferedDuration: 0.5)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        silence.frameLength = 160
        silence.floatChannelData?[0].update(repeating: 0, count: Int(silence.frameLength))
        let receivedAt = Date()
        XCTAssertFalse(relay.hasRecentAudio(at: receivedAt))
        relay.append(silence, receivedAt: receivedAt)
        XCTAssertTrue(relay.hasRecentAudio(at: receivedAt.addingTimeInterval(1)))
        XCTAssertFalse(relay.hasRecentAudio(at: receivedAt.addingTimeInterval(3)))
        relay.discardBufferedAudio()
        XCTAssertFalse(relay.hasRecentAudio(at: receivedAt.addingTimeInterval(1)))
    }

    func testInputTapUsesLowLatencyBufferSize() {
        XCTAssertEqual(AVFoundationAudioRecorder.inputTapBufferSize, 512)
    }

    func testPreparedInputFastPathAcceptsUnchangedMicrophoneGeneration() {
        let signature = PreparedInputEngineSignature(
            deviceID: 7,
            preferredMicrophoneID: AudioDeviceManager.automaticDeviceID,
            generation: 3
        )

        XCTAssertTrue(AVFoundationAudioRecorder.canReusePreparedInputEngine(
            prepared: signature,
            current: signature
        ))
    }

    func testPreparedInputFastPathRejectsDefaultBluetoothDeviceSwitch() {
        let prepared = PreparedInputEngineSignature(
            deviceID: 7,
            preferredMicrophoneID: AudioDeviceManager.automaticDeviceID,
            generation: 3
        )
        let bluetoothInput = PreparedInputEngineSignature(
            deviceID: 42,
            preferredMicrophoneID: AudioDeviceManager.automaticDeviceID,
            generation: 4
        )

        XCTAssertFalse(AVFoundationAudioRecorder.canReusePreparedInputEngine(
            prepared: prepared,
            current: bluetoothInput
        ))
    }

    func testPreparedInputFastPathRejectsPreferredMicrophoneSwitch() {
        let prepared = PreparedInputEngineSignature(
            deviceID: 7,
            preferredMicrophoneID: "built-in",
            generation: 3
        )
        let bluetoothInput = PreparedInputEngineSignature(
            deviceID: 42,
            preferredMicrophoneID: "bluetooth-headset",
            generation: 4
        )

        XCTAssertFalse(AVFoundationAudioRecorder.canReusePreparedInputEngine(
            prepared: prepared,
            current: bluetoothInput
        ))
    }

    func testPreparedInputFastPathRejectsConfigurationGenerationChangeOnSameDevice() {
        let prepared = PreparedInputEngineSignature(
            deviceID: 42,
            preferredMicrophoneID: "bluetooth-headset",
            generation: 3
        )
        let reconfiguredInput = PreparedInputEngineSignature(
            deviceID: 42,
            preferredMicrophoneID: "bluetooth-headset",
            generation: 4
        )

        XCTAssertFalse(AVFoundationAudioRecorder.canReusePreparedInputEngine(
            prepared: prepared,
            current: reconfiguredInput
        ))
    }

    func testAutomaticDefaultInputChangeInvalidatesPreparedInputGeneration() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let audioDeviceManager = MockAudioDeviceManager(defaultInputDeviceID: 7)
        let recorder = AVFoundationAudioRecorder(
            settingsStore: SettingsStore(defaults: defaults),
            audioDeviceManager: audioDeviceManager,
            preparesInputAutomatically: false
        )
        let initialGeneration = recorder.preparedInputGenerationForTesting

        audioDeviceManager.simulateDefaultInputDeviceChange()

        XCTAssertEqual(recorder.preparedInputGenerationForTesting, initialGeneration + 1)
    }

    func testPreferredMicrophoneChangeInvalidatesPreparedInputGeneration() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = SettingsStore(defaults: defaults)
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(
                resolvedInputDeviceIDs: ["bluetooth-headset": 42],
                defaultInputDeviceID: 7
            ),
            preparesInputAutomatically: false
        )
        let initialGeneration = recorder.preparedInputGenerationForTesting

        settingsStore.preferredMicrophoneID = "bluetooth-headset"

        XCTAssertEqual(recorder.preparedInputGenerationForTesting, initialGeneration + 1)
    }

    func testInstantVoiceInputChangeInvalidatesPreparedInputGeneration() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = SettingsStore(defaults: defaults)
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: nil),
            preparesInputAutomatically: false
        )
        let initialGeneration = recorder.preparedInputGenerationForTesting

        settingsStore.instantVoiceInputEnabled = true

        XCTAssertEqual(recorder.preparedInputGenerationForTesting, initialGeneration + 1)
    }

    func testInstantVoiceInputUsesHalfSecondPreRoll() {
        XCTAssertEqual(AVFoundationAudioRecorder.instantVoiceInputPreRollDuration, 0.5)
    }

    func testInstantVoiceInputUsesFifteenMinuteIdleWindow() {
        XCTAssertEqual(AVFoundationAudioRecorder.instantVoiceInputIdleTimeout, 15 * 60)
    }

    func testInstantVoiceInputWarmWindowExpiresAfterIdleTimeout() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.instantVoiceInputEnabled = true
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: 7),
            preparesInputAutomatically: false,
            instantVoiceInputIdleTimeout: 0.05
        )

        recorder.beginInstantVoiceInputWarmWindowForTesting()

        XCTAssertTrue(recorder.instantVoiceInputWarmWindowIsActiveForTesting)
        let released = expectation(description: "Instant voice input is released after being idle")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
            XCTAssertFalse(recorder.instantVoiceInputWarmWindowIsActiveForTesting)
            released.fulfill()
        }
        wait(for: [released], timeout: 1)
    }

    func testInstantVoiceInputStartsColdUntilARecordingCompletes() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.instantVoiceInputEnabled = true
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: nil),
            preparesInputAutomatically: false
        )

        XCTAssertFalse(recorder.instantVoiceInputWarmWindowIsActiveForTesting)
    }

    func testDisablingInstantVoiceInputCancelsActiveWarmWindow() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.instantVoiceInputEnabled = true
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: 7),
            preparesInputAutomatically: false
        )
        recorder.beginInstantVoiceInputWarmWindowForTesting()

        settingsStore.instantVoiceInputEnabled = false

        XCTAssertFalse(recorder.instantVoiceInputWarmWindowIsActiveForTesting)
    }

    func testSelectingBuiltInMicrophoneCancelsActiveWarmWindow() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.instantVoiceInputEnabled = true
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(
                resolvedInputDeviceIDs: ["built-in": 8],
                defaultInputDeviceID: 7,
                builtInDeviceIDs: [8]
            ),
            preparesInputAutomatically: false
        )
        recorder.beginInstantVoiceInputWarmWindowForTesting()
        XCTAssertTrue(recorder.instantVoiceInputWarmWindowIsActiveForTesting)

        settingsStore.preferredMicrophoneID = "built-in"

        XCTAssertFalse(recorder.instantVoiceInputWarmWindowIsActiveForTesting)
    }

    func testPreparedInputSuspendsAndRebuildsAcrossSleepLifecycle() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let recorder = AVFoundationAudioRecorder(
            settingsStore: SettingsStore(defaults: defaults),
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: nil),
            preparesInputAutomatically: false
        )
        let initialGeneration = recorder.preparedInputGenerationForTesting

        recorder.suspendPreparedInputForTesting()

        XCTAssertTrue(recorder.preparedInputIsSuspendedForTesting)
        XCTAssertEqual(recorder.preparedInputGenerationForTesting, initialGeneration + 1)

        recorder.resumePreparedInputForTesting()

        XCTAssertFalse(recorder.preparedInputIsSuspendedForTesting)
        XCTAssertEqual(recorder.preparedInputGenerationForTesting, initialGeneration + 2)
    }

    func testValidateInputFormatAcceptsUsableMicrophoneFormat() throws {
        XCTAssertNoThrow(try AVFoundationAudioRecorder.validateInputFormat(channelCount: 1, sampleRate: 44100))
    }

    func testValidateInputFormatRejectsZeroChannelFormat() throws {
        XCTAssertThrowsError(try AVFoundationAudioRecorder.validateInputFormat(
            channelCount: 0,
            sampleRate: 44100
        )) { error in
            XCTAssertEqual(error as? AVFoundationAudioRecorder.RecorderError, .inputDeviceUnavailable)
        }
    }

    func testValidateInputFormatRejectsZeroSampleRate() throws {
        XCTAssertThrowsError(try AVFoundationAudioRecorder.validateInputFormat(
            channelCount: 1,
            sampleRate: 0
        )) { error in
            XCTAssertEqual(error as? AVFoundationAudioRecorder.RecorderError, .inputDeviceUnavailable)
        }
    }

    func testFormatNotSupportedIsRecoverableDuringInputReconfiguration() {
        let error = NSError(
            domain: "com.apple.coreaudio.avfaudio",
            code: Int(kAudioUnitErr_FormatNotSupported)
        )

        XCTAssertTrue(AVFoundationAudioRecorder.isRecoverableInputReconfigurationError(error))
    }

    func testUnrelatedAudioStartupErrorIsNotRecoverable() {
        let error = NSError(domain: "AudioRecorderTests", code: 99)

        XCTAssertFalse(AVFoundationAudioRecorder.isRecoverableInputReconfigurationError(error))
    }

    func testAudioTapExceptionIsRecoverableDuringInputReconfiguration() {
        let error = NSError(domain: "ai.gulu.app.typeflux.audio-tap", code: 1)

        XCTAssertTrue(AVFoundationAudioRecorder.isRecoverableInputReconfigurationError(error))
    }

    func testRequireInputDeviceRejectsMissingDevice() {
        XCTAssertThrowsError(try AVFoundationAudioRecorder.requireInputDeviceID(nil)) { error in
            XCTAssertEqual(error as? AVFoundationAudioRecorder.RecorderError, .inputDeviceUnavailable)
        }
        XCTAssertThrowsError(try AVFoundationAudioRecorder.requireInputDeviceID(kAudioObjectUnknown)) { error in
            XCTAssertEqual(error as? AVFoundationAudioRecorder.RecorderError, .inputDeviceUnavailable)
        }
    }

    func testRequireInputDeviceAcceptsAvailableDevice() throws {
        XCTAssertEqual(try AVFoundationAudioRecorder.requireInputDeviceID(42), 42)
    }

    func testStartWithoutResolvedInputDeviceThrowsInsteadOfInstallingTap() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let recorder = AVFoundationAudioRecorder(
            settingsStore: SettingsStore(defaults: defaults),
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: nil),
            preparesInputAutomatically: false
        )

        XCTAssertThrowsError(try recorder.start(levelHandler: { _ in }, audioBufferHandler: nil)) { error in
            XCTAssertEqual(error as? AVFoundationAudioRecorder.RecorderError, .inputDeviceUnavailable)
        }
    }

    func testRecordingBufferConverterKeepsFileFormatWhenInputSampleRateChanges() throws {
        let targetFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48000,
            channels: 1,
            interleaved: false
        ))
        let bluetoothFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 24000,
            channels: 1,
            interleaved: false
        ))
        let settledFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48000,
            channels: 2,
            interleaved: false
        ))
        let bluetoothBuffer = try makeTestBuffer(format: bluetoothFormat, frameLength: 240, amplitude: 0.25)
        let settledBuffer = try makeTestBuffer(format: settledFormat, frameLength: 480, amplitude: 0.25)
        let converter = AudioRecordingBufferConverter(targetFormat: targetFormat)

        let convertedBluetoothBuffer = try converter.convert(bluetoothBuffer)
        let convertedSettledBuffer = try converter.convert(settledBuffer)

        XCTAssertEqual(convertedBluetoothBuffer.format, targetFormat)
        XCTAssertEqual(convertedSettledBuffer.format, targetFormat)
        XCTAssertGreaterThan(convertedBluetoothBuffer.frameLength, 0)
        XCTAssertGreaterThan(convertedSettledBuffer.frameLength, 0)
        XCTAssertGreaterThan(peakAmplitude(in: convertedBluetoothBuffer), 0.1)
        XCTAssertGreaterThan(peakAmplitude(in: convertedSettledBuffer), 0.1)
    }

    func testAutomaticInputFollowsSystemDefaultDeviceChanges() {
        XCTAssertTrue(AVFoundationAudioRecorder.shouldFollowSystemDefaultInputDevice(
            preferredMicrophoneID: AudioDeviceManager.automaticDeviceID
        ))
    }

    func testExplicitInputIgnoresSystemDefaultDeviceChanges() {
        XCTAssertFalse(AVFoundationAudioRecorder.shouldFollowSystemDefaultInputDevice(
            preferredMicrophoneID: "external-microphone"
        ))
    }

    func testRebuildAudioEngineReplacesStaleEngineInstance() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let recorder = AVFoundationAudioRecorder(
            settingsStore: SettingsStore(defaults: defaults),
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: nil),
            preparesInputAutomatically: false
        )
        let originalIdentifier = recorder.audioEngineIdentifierForTesting

        recorder.rebuildAudioEngineForTesting()

        XCTAssertNotEqual(recorder.audioEngineIdentifierForTesting, originalIdentifier)
    }

    func testPrepareEngineForRecordingSessionReplacesStaleEngineInstance() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let recorder = AVFoundationAudioRecorder(
            settingsStore: SettingsStore(defaults: defaults),
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: nil),
            preparesInputAutomatically: false
        )
        let originalIdentifier = recorder.audioEngineIdentifierForTesting

        recorder.prepareEngineForRecordingSessionForTesting()

        XCTAssertNotEqual(recorder.audioEngineIdentifierForTesting, originalIdentifier)
    }

    func testResolvedInputDeviceUsesPreferredMicrophoneWhenAvailable() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.preferredMicrophoneID = "external-mic"
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(
                resolvedInputDeviceIDs: ["external-mic": 42],
                defaultInputDeviceID: 7
            ),
            preparesInputAutomatically: false
        )

        XCTAssertEqual(recorder.resolvedInputDeviceIDForTesting(), 42)
        XCTAssertEqual(settingsStore.preferredMicrophoneID, "external-mic")
    }

    func testAutomaticModeRecordsFromTheAutomaticInputAndExplicitModeKeepsTheChoice() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(defaults: defaults)
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(
                resolvedInputDeviceIDs: ["airpods": 9],
                defaultInputDeviceID: 9,
                automaticInputDeviceID: 3
            ),
            preparesInputAutomatically: false
        )

        XCTAssertEqual(recorder.resolvedInputDeviceIDForTesting(), 3)
        XCTAssertFalse(recorder.activeInputIsBluetooth)
        settingsStore.preferredMicrophoneID = "airpods"
        XCTAssertEqual(recorder.resolvedInputDeviceIDForTesting(), 9)
    }

    func testExplicitInputDeviceForRecordingIsNilInAutomaticMode() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(defaults: defaults)
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: 9),
            preparesInputAutomatically: false
        )

        XCTAssertNil(recorder.explicitInputDeviceIDForRecordingForTesting())
        XCTAssertEqual(recorder.resolvedInputDeviceIDForTesting(), 9)
    }

    func testExplicitInputDeviceForRecordingUsesPreferredMicrophoneWhenAvailable() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.preferredMicrophoneID = "external-mic"
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(
                resolvedInputDeviceIDs: ["external-mic": 42],
                defaultInputDeviceID: 7
            ),
            preparesInputAutomatically: false
        )

        XCTAssertEqual(recorder.explicitInputDeviceIDForRecordingForTesting(), 42)
        XCTAssertEqual(settingsStore.preferredMicrophoneID, "external-mic")
    }

    func testIdlePreparationKeepsUnavailablePreferenceUntilLegacyStartup() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults)
        settings.preferredMicrophoneID = "disconnected-mic"
        let devices = MockAudioDeviceManager(defaultInputDeviceID: 7)
        let selection = RecordingInputSelection(settings: settings, devices: devices) { true }
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settings,
            audioDeviceManager: devices,
            configureInput: { _, id in
                XCTAssertEqual(id, 7)
                XCTAssertEqual(settings.preferredMicrophoneID, "")
                throw AVFoundationAudioRecorder.RecorderError.inputDeviceUnavailable
            },
            preparesInputAutomatically: false
        )

        XCTAssertNil(recorder.resolvedInputDeviceIDForTesting())
        XCTAssertEqual(settings.preferredMicrophoneID, "disconnected-mic")
        XCTAssertThrowsError(try recorder.start(
            levelHandler: { _ in }, audioBufferHandler: nil, inputSelection: selection
        )) { error in
            XCTAssertEqual(error as? AVFoundationAudioRecorder.RecorderError, .inputDeviceUnavailable)
        }
        XCTAssertEqual(settings.preferredMicrophoneID, "")
    }

    func testLegacyRecoveryNotificationCannotScheduleAnotherWarmBuild() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults)
        settings.preferredMicrophoneID = "disconnected-mic"
        settings.instantVoiceInputEnabled = true
        let devices = MockAudioDeviceManager(defaultInputDeviceID: 7)
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settings, audioDeviceManager: devices,
            configureInput: { _, id in
                XCTAssertEqual(id, 7)
                throw AVFoundationAudioRecorder.RecorderError.inputDeviceUnavailable
            }
        )
        recorder.beginInstantVoiceInputWarmWindowForTesting()
        recorder.drainPreparedInputForTesting()
        XCTAssertTrue(recorder.instantVoiceInputWarmWindowIsActiveForTesting)

        // Deliver the reset notification during routing, before the foreground engine is taken.
        let interruptedRouting = expectation(description: "Automatic route resolved")
        devices.onAutomaticSelection = {
            XCTAssertEqual(settings.preferredMicrophoneID, "")
            XCTAssertFalse(recorder.instantVoiceInputWarmWindowIsActiveForTesting)
            NotificationCenter.default.post(name: .preferredMicrophoneDidChange, object: settings)
            XCTAssertFalse(recorder.preparedInputBuildIsPendingForTesting)
            interruptedRouting.fulfill()
        }
        let selection = RecordingInputSelection(settings: settings, devices: devices) { true }
        XCTAssertThrowsError(try recorder.start(
            levelHandler: { _ in }, audioBufferHandler: nil, inputSelection: selection
        ))
        wait(for: [interruptedRouting], timeout: 1)
    }

    func testLegacyDeviceInitializationFailureRetriesWithAutomaticInput() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults)
        settings.preferredMicrophoneID = "wired"
        let devices = MockAudioDeviceManager(resolvedInputDeviceIDs: ["wired": 10], defaultInputDeviceID: 7)
        let selection = RecordingInputSelection(settings: settings, devices: devices) { true }
        var resolved: [AudioDeviceID] = []
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settings, audioDeviceManager: devices,
            configureInput: { _, id in
                resolved.append(id)
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FailedInitialization))
            },
            preparesInputAutomatically: false
        )

        XCTAssertThrowsError(try recorder.start(
            levelHandler: { _ in }, audioBufferHandler: nil, inputSelection: selection
        ))
        XCTAssertEqual(resolved, [10, 7])
        XCTAssertEqual(settings.preferredMicrophoneID, "")
    }

    func testCancelledLegacyBindingFailureKeepsPreferredMicrophone() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults)
        settings.preferredMicrophoneID = "wired"
        let devices = MockAudioDeviceManager(resolvedInputDeviceIDs: ["wired": 10], defaultInputDeviceID: 7)
        let selection = RecordingInputSelection(settings: settings, devices: devices) { true }
        let cancellation = AudioStartupCancellation()
        var resolved: [AudioDeviceID] = []
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settings, audioDeviceManager: devices,
            configureInput: { _, id in
                resolved.append(id)
                cancellation.cancel()
                throw AVFoundationAudioRecorder.RecorderError.inputDeviceUnavailable
            },
            preparesInputAutomatically: false
        )

        XCTAssertThrowsError(try recorder.start(
            levelHandler: { _ in }, audioBufferHandler: nil, inputSelection: selection, cancellation: cancellation
        )) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(resolved, [10])
        XCTAssertEqual(settings.preferredMicrophoneID, "wired")
        XCTAssertThrowsError(try recorder.stop())
    }

    func testResolvedInputDeviceUsesDefaultMicrophoneInAutomaticMode() throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(defaults: defaults)
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: 9),
            preparesInputAutomatically: false
        )

        XCTAssertEqual(recorder.resolvedInputDeviceIDForTesting(), 9)
        XCTAssertEqual(settingsStore.preferredMicrophoneID, AudioDeviceManager.automaticDeviceID)
    }

    func testDelayedMuteBeginsAfterConfiguredSleep() async throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.muteSystemOutputDuringRecording = true

        let beginExpectation = expectation(description: "Delayed mute begins")
        let muter = MockSystemAudioOutputMuter(beginExpectation: beginExpectation)
        let sleepController = SleepController()
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            outputMuter: muter,
            preparesInputAutomatically: false,
            sleep: { duration in
                await sleepController.sleep(for: duration)
            }
        )

        recorder.beginMutedSessionAfterDelayForTesting()
        await sleepController.waitUntilSleeping()
        XCTAssertEqual(muter.beginCallCount, 0)

        await sleepController.resume()
        await fulfillment(of: [beginExpectation], timeout: 1.0)
        XCTAssertEqual(muter.beginCallCount, 1)
    }

    func testDelayedMuteUsesShortDelayWhenPersistedSoundEffectsValueIsEnabled() async throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.soundEffectsEnabled = true
        settingsStore.muteSystemOutputDuringRecording = true

        let sleepController = SleepController()
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            outputMuter: MockSystemAudioOutputMuter(),
            preparesInputAutomatically: false,
            sleep: { duration in
                await sleepController.sleep(for: duration)
            }
        )

        recorder.beginMutedSessionAfterDelayForTesting()
        await sleepController.waitUntilSleeping()

        let durations = await sleepController.recordedDurations()
        XCTAssertEqual(durations, [.milliseconds(180)])
        recorder.cancelMutedSessionForTesting()
        await sleepController.resume()
    }

    func testDelayedMuteUsesShortDelayWhenSoundEffectsAreDisabled() async throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.soundEffectsEnabled = false
        settingsStore.muteSystemOutputDuringRecording = true

        let sleepController = SleepController()
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            outputMuter: MockSystemAudioOutputMuter(),
            preparesInputAutomatically: false,
            sleep: { duration in
                await sleepController.sleep(for: duration)
            }
        )

        recorder.beginMutedSessionAfterDelayForTesting()
        await sleepController.waitUntilSleeping()

        let durations = await sleepController.recordedDurations()
        XCTAssertEqual(durations, [.milliseconds(180)])
        recorder.cancelMutedSessionForTesting()
        await sleepController.resume()
    }

    func testStoppingBeforeDelayedMutePreventsMuteSession() async throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(defaults: defaults)
        settingsStore.muteSystemOutputDuringRecording = true

        let muter = MockSystemAudioOutputMuter()
        let sleepController = SleepController()
        let recorder = AVFoundationAudioRecorder(
            settingsStore: settingsStore,
            outputMuter: muter,
            preparesInputAutomatically: false,
            sleep: { duration in
                await sleepController.sleep(for: duration)
            }
        )

        recorder.beginMutedSessionAfterDelayForTesting()
        await sleepController.waitUntilSleeping()
        recorder.cancelMutedSessionForTesting()
        await sleepController.resume()
        await Task.yield()

        XCTAssertEqual(muter.beginCallCount, 0)
        XCTAssertEqual(muter.endCallCount, 1)
    }

    func testCancelRestoresOutputAfterAnInFlightMute() async throws {
        let suiteName = "AVFoundationAudioRecorderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let muteStarted = expectation(description: "Mute started")
        let allowMuteToFinish = DispatchSemaphore(value: 0)
        let cancellationStarted = expectation(description: "Cancellation started")
        let cancellationFinished = expectation(description: "Cancellation finished")
        let prematureRestore = expectation(description: "Restore before mute finished")
        prematureRestore.isInverted = true
        let events = OrderedValueRecorder()
        let muter = MockSystemAudioOutputMuter(onBegin: {
            muteStarted.fulfill()
            _ = allowMuteToFinish.wait(timeout: .now() + 2)
            events.append(1)
        }, onEnd: {
            if events.values.isEmpty { prematureRestore.fulfill() }
            events.append(2)
        })
        let recorder = AVFoundationAudioRecorder(
            settingsStore: SettingsStore(defaults: defaults),
            audioDeviceManager: MockAudioDeviceManager(defaultInputDeviceID: nil),
            outputMuter: muter, preparesInputAutomatically: false, sleep: { _ in }
        )

        recorder.beginMutedSessionAfterDelayForTesting()
        await fulfillment(of: [muteStarted], timeout: 1)
        DispatchQueue.global().async(execute: DispatchWorkItem {
            cancellationStarted.fulfill()
            recorder.cancelMutedSessionForTesting()
            cancellationFinished.fulfill()
        })
        await fulfillment(of: [cancellationStarted], timeout: 1)
        await fulfillment(of: [prematureRestore], timeout: 0.05)
        allowMuteToFinish.signal()
        await fulfillment(of: [cancellationFinished], timeout: 1)

        XCTAssertEqual(events.values, [1, 2])
    }

    func testAudioBufferWriteCoordinatorDrainWaitsForQueuedWork() async {
        let coordinator = AudioBufferWriteCoordinator()
        let started = expectation(description: "Queued work started")

        coordinator.enqueue {
            started.fulfill()
            Thread.sleep(forTimeInterval: 0.08)
        }

        await fulfillment(of: [started], timeout: 1.0)

        let start = Date()
        coordinator.drain()
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertGreaterThanOrEqual(elapsed, 0.02)
    }

    func testAudioBufferWriteCoordinatorDrainIncludesMultipleQueuedOperations() {
        let coordinator = AudioBufferWriteCoordinator()
        let recorder = OrderedValueRecorder()

        coordinator.enqueue {
            recorder.append(1)
        }
        coordinator.enqueue {
            recorder.append(2)
        }

        coordinator.drain()

        XCTAssertEqual(recorder.values, [1, 2])
    }

    func testSilentInputRecoveryTriggersWhenNoStartupBuffersArrive() {
        XCTAssertTrue(AVFoundationAudioRecorder.shouldRecoverSilentInput(
            isRecording: true,
            callbackCountAtStart: 4,
            currentCallbackCount: 4,
            peakInputPowerSinceStart: -.infinity
        ))
    }

    func testSilentInputRecoveryTriggersWhenStartupBuffersAreSilent() {
        XCTAssertTrue(AVFoundationAudioRecorder.shouldRecoverSilentInput(
            isRecording: true,
            callbackCountAtStart: 4,
            currentCallbackCount: 7,
            peakInputPowerSinceStart: -60
        ))
    }

    func testSilentInputRecoveryDoesNotTriggerAfterAudibleStartupInput() {
        XCTAssertFalse(AVFoundationAudioRecorder.shouldRecoverSilentInput(
            isRecording: true,
            callbackCountAtStart: 4,
            currentCallbackCount: 7,
            peakInputPowerSinceStart: -30
        ))
    }

    func testSilentInputRecoveryDoesNotTriggerForLowButNonZeroStartupInput() {
        XCTAssertFalse(AVFoundationAudioRecorder.shouldRecoverSilentInput(
            isRecording: true,
            callbackCountAtStart: 4,
            currentCallbackCount: 7,
            peakInputPowerSinceStart: -56
        ))
    }

    func testSilentInputRecoveryDoesNotTriggerAfterRecordingStops() {
        XCTAssertFalse(AVFoundationAudioRecorder.shouldRecoverSilentInput(
            isRecording: false,
            callbackCountAtStart: 4,
            currentCallbackCount: 4,
            peakInputPowerSinceStart: -.infinity
        ))
    }

    func testReplacementInputHealthAcceptsSilentBuffersWhenCallbacksResume() {
        XCTAssertFalse(AVFoundationAudioRecorder.shouldRecoverInputHealth(
            requiresAudibleInput: false,
            callbackCountAtStart: 0,
            currentCallbackCount: 2,
            peakInputPowerSinceStart: -60
        ))
    }

    func testReplacementInputHealthRetriesWhenNoCallbacksResume() {
        XCTAssertTrue(AVFoundationAudioRecorder.shouldRecoverInputHealth(
            requiresAudibleInput: false,
            callbackCountAtStart: 0,
            currentCallbackCount: 0,
            peakInputPowerSinceStart: -.infinity
        ))
    }

    private func makeTestBuffer(
        format: AVAudioFormat,
        frameLength: AVAudioFrameCount,
        amplitude: Float = 0
    ) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength))
        buffer.frameLength = frameLength
        if amplitude != 0, let channelData = buffer.floatChannelData {
            for channel in 0 ..< Int(format.channelCount) {
                for frame in 0 ..< Int(frameLength) {
                    channelData[channel][frame] = frame.isMultiple(of: 2) ? amplitude : -amplitude
                }
            }
        }
        return buffer
    }

    private func peakAmplitude(in buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0] else { return 0 }
        return (0 ..< Int(buffer.frameLength)).reduce(0) { peak, index in
            max(peak, abs(samples[index]))
        }
    }
}

private final class MockAudioDeviceManager: AudioDeviceManaging {
    var onAutomaticSelection: (() -> Void)?
    private let automaticSelectionLock = NSLock()
    private let devices: [AudioInputDevice]
    private let resolvedInputDeviceIDs: [String: AudioDeviceID]
    private let defaultInputDevice: AudioDeviceID?
    private let automaticInputDevice: AudioDeviceID?
    private let builtInDeviceIDs: Set<AudioDeviceID>
    private var defaultInputDeviceChangeHandler: (@Sendable () -> Void)?

    init(
        devices: [AudioInputDevice] = [],
        resolvedInputDeviceIDs: [String: AudioDeviceID] = [:],
        defaultInputDeviceID: AudioDeviceID? = nil,
        automaticInputDeviceID: AudioDeviceID? = nil,
        builtInDeviceIDs: Set<AudioDeviceID> = []
    ) {
        self.devices = devices
        self.resolvedInputDeviceIDs = resolvedInputDeviceIDs
        defaultInputDevice = defaultInputDeviceID
        automaticInputDevice = automaticInputDeviceID ?? defaultInputDeviceID
        self.builtInDeviceIDs = builtInDeviceIDs
    }

    func automaticRecordingInputDeviceID() -> AudioDeviceID? {
        let observer = automaticSelectionLock.withLock {
            defer { onAutomaticSelection = nil }
            return onAutomaticSelection
        }
        observer?()
        return automaticInputDevice
    }

    func availableInputDevices() -> [AudioInputDevice] {
        devices
    }

    func resolveInputDeviceID(for uniqueID: String) -> AudioDeviceID? {
        resolvedInputDeviceIDs[uniqueID]
    }

    func defaultInputDeviceID() -> AudioDeviceID? {
        defaultInputDevice
    }

    func isBuiltInInputDevice(_ deviceID: AudioDeviceID) -> Bool {
        builtInDeviceIDs.contains(deviceID)
    }

    func observeDefaultInputDeviceChanges(
        _ handler: @escaping @Sendable () -> Void
    ) -> AudioInputDeviceChangeObservation? {
        defaultInputDeviceChangeHandler = handler
        return MockAudioInputDeviceChangeObservation()
    }

    func simulateDefaultInputDeviceChange() {
        defaultInputDeviceChangeHandler?()
    }
}

private final class MockAudioInputDeviceChangeObservation: AudioInputDeviceChangeObservation {
    func cancel() {}
}

private final class MockSystemAudioOutputMuter: SystemAudioOutputMuting {
    private let beginExpectation: XCTestExpectation?
    private let onBegin: () -> Void
    private let onEnd: () -> Void
    private(set) var beginCallCount = 0
    private(set) var endCallCount = 0

    init(
        beginExpectation: XCTestExpectation? = nil,
        onBegin: @escaping () -> Void = {},
        onEnd: @escaping () -> Void = {}
    ) {
        self.beginExpectation = beginExpectation
        self.onBegin = onBegin
        self.onEnd = onEnd
    }

    func beginMutedSession() {
        beginCallCount += 1
        beginExpectation?.fulfill()
        onBegin()
    }

    func endMutedSession() {
        endCallCount += 1
        onEnd()
    }
}

private actor SleepController {
    private var continuation: CheckedContinuation<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var durations: [Duration] = []

    func sleep(for duration: Duration) async {
        durations.append(duration)
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            let waiters = self.waiters
            self.waiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }
    }

    func waitUntilSleeping() async {
        if continuation != nil {
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }

    func recordedDurations() -> [Duration] {
        durations
    }
}

private final class OrderedValueRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int] = []

    func append(_ value: Int) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [Int] {
        lock.lock()
        let values = storage
        lock.unlock()
        return values
    }
}
