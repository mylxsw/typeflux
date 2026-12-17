import AVFoundation
import Foundation

extension WorkflowController {
    @MainActor
    func presentReadyRecording() {
        guard isRecording, isAudioRecorderStarted,
              recordingAudioReadiness?.isReady == true else { return }
        RecordingStartupLatencyTrace.shared.mark("workflow.recording_ready", logSummary: true)
        appState.setStatus(.recording)
        let hint = currentRecordingHintPresentation()
        if recordingMode == .locked {
            overlayController.showLockedRecording(hintText: hint.text, autoHideHintAfter: hint.autoHideAfter)
        } else {
            overlayController.show(hintText: hint.text, autoHideHintAfter: hint.autoHideAfter)
        }
    }

    static func audioStartFailureMessage(for error: Error) -> String {
        L(audioStartFailureLocalizationKey(for: error))
    }

    static func audioStartFailureLocalizationKey(for error: Error) -> String {
        if let recorderError = error as? AVFoundationAudioRecorder.RecorderError {
            switch recorderError {
            case .inputDeviceUnavailable:
                return "workflow.audioStart.noMicrophone"
            case .inputStartupTimedOut:
                return "workflow.audioStart.microphoneNotReady"
            }
        }

        if AVFoundationAudioRecorder.isRecoverableInputReconfigurationError(error) {
            return "workflow.audioStart.microphoneNotReady"
        }
        return "workflow.audioStart.genericFailure"
    }

    func claimFeatureMicrophone() async throws {
        guard FeatureProcess.enabled else { return }
        let data = try await FeatureProcess.route(.init(destination: .host, action: "claimVoice", payload: Data(FeatureProcess.role.rawValue.utf8)))
        guard try JSONDecoder().decode(Bool.self, from: data) else { throw FeatureRPC.Failure.busy }
    }

    func startAudioRecorderWithStartupRetry(
        cancellation: AudioStartupCancellation,
        levelHandler: @escaping (Float) -> Void,
        audioBufferHandler: ((AVAudioPCMBuffer) -> Void)?
    ) async throws {
        try await claimFeatureMicrophone()
        let microphonePreference = settingsStore.microphonePreference
        var attempt = 1
        while true {
            try cancellation.check()
            do {
                try await audioRecorder.startInBackground(
                    levelHandler: levelHandler, audioBufferHandler: audioBufferHandler, cancellation: cancellation
                )
                return
            } catch {
                try cancellation.check()
                let maxAttemptCount = Self.audioStartupMaxAttemptCount(for: error)
                guard
                    AVFoundationAudioRecorder.isRecoverableInputReconfigurationError(error),
                    isRecording,
                    // The recorder already tried Automatic after clearing a failed selection.
                    // A new attempt would lose its exclusion of the failed device.
                    settingsStore.microphonePreference == microphonePreference,
                    attempt < maxAttemptCount
                else {
                    throw error
                }

                NetworkDebugLogger.logMessage(
                    """
                    [Audio Recorder] Microphone input is reconfiguring; retrying with a fresh audio engine.
                    attempt: \(attempt)
                    maxAttempts: \(maxAttemptCount)
                    retryDelayMilliseconds: 250
                    """
                )
                await sleep(Self.audioStartupRetryDelay)
                guard isRecording, settingsStore.microphonePreference == microphonePreference else {
                    throw error
                }
                attempt += 1
            }
        }
    }

    static func audioStartupMaxAttemptCount(for error: Error) -> Int {
        if let recorderError = error as? AVFoundationAudioRecorder.RecorderError,
           recorderError == .inputStartupTimedOut
        {
            return audioStartupMaxAttemptCount
        }

        return AVFoundationAudioRecorder.isRecoverableInputReconfigurationError(error)
            ? audioReconfigurationStartupMaxAttemptCount
            : audioStartupMaxAttemptCount
    }
}
