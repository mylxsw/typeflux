import AVFoundation
import Foundation

struct AudioRecorderStartupTiming: Sendable, Equatable {
    let audioEngineStartedAt: Date?
    let firstAudioBufferAt: Date?
    var firstAudioSignalAt: Date? = nil
    var leadingZeroDuration: TimeInterval? = nil
}

struct AudioFile: Sendable {
    let fileURL: URL
    let duration: TimeInterval
    let startupTiming: AudioRecorderStartupTiming?

    init(
        fileURL: URL,
        duration: TimeInterval,
        startupTiming: AudioRecorderStartupTiming? = nil
    ) {
        self.fileURL = fileURL
        self.duration = duration
        self.startupTiming = startupTiming
    }
}

protocol AudioRecorder {
    func start(
        levelHandler: @escaping (Float) -> Void,
        audioBufferHandler: ((AVAudioPCMBuffer) -> Void)?
    ) throws
    func start(
        levelHandler: @escaping (Float) -> Void,
        audioBufferHandler: ((AVAudioPCMBuffer) -> Void)?,
        inputSelection: RecordingInputSelection?,
        cancellation: AudioStartupCancellation
    ) throws
    func stop() throws -> AudioFile
    /// Whether the current recording captures from a Bluetooth headset. Such inputs
    /// deliver digital silence while the headset switches profiles.
    var activeInputIsBluetooth: Bool { get }
}

extension AudioRecorder {
    var activeInputIsBluetooth: Bool {
        false
    }

    func start(
        levelHandler: @escaping (Float) -> Void,
        audioBufferHandler: ((AVAudioPCMBuffer) -> Void)?,
        inputSelection _: RecordingInputSelection?,
        cancellation: AudioStartupCancellation
    ) throws {
        try cancellation.check()
        try start(levelHandler: levelHandler, audioBufferHandler: audioBufferHandler)
    }

    /// Hardware start may block inside a driver. Keep it off the workflow/UI executor.
    func startInBackground(
        levelHandler: @escaping (Float) -> Void,
        audioBufferHandler: ((AVAudioPCMBuffer) -> Void)?,
        cancellation: AudioStartupCancellation = AudioStartupCancellation()
    ) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                AudioRecorderStartupQueue.queue.async {
                    do {
                        try cancellation.check()
                        try self.start(
                            levelHandler: levelHandler, audioBufferHandler: audioBufferHandler,
                            inputSelection: nil, cancellation: cancellation
                        )
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    func start(levelHandler: @escaping (Float) -> Void) throws {
        try start(levelHandler: levelHandler, audioBufferHandler: nil)
    }
}

private enum AudioRecorderStartupQueue {
    static let queue = DispatchQueue(label: "typeflux.audio.startup", qos: .userInitiated)
}

/// Cancellation must never wait for a driver call or a preference write.
final class AudioStartupCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }

    func check() throws {
        if isCancelled { throw CancellationError() }
    }
}

final class AudioStartupAttempt<Output>: @unchecked Sendable {
    let id = UUID()
    private let condition = NSCondition()
    private var result: Result<Output, Error>?
    private var timedOut = false
    let cancellation: AudioStartupCancellation

    init(cancellation: AudioStartupCancellation) {
        self.cancellation = cancellation
    }

    var isCancelled: Bool {
        if cancellation.isCancelled { return true }
        condition.lock()
        defer { condition.unlock() }
        return timedOut
    }

    func check() throws {
        try cancellation.check()
        if condition.withLock({ timedOut }) {
            throw AVFoundationAudioRecorder.RecorderError.inputStartupTimedOut
        }
    }

    func complete(_ result: Result<Output, Error>) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !timedOut else { return false }
        self.result = result
        condition.signal()
        return true
    }

    func wait(timeout: TimeInterval) throws -> Output {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while result == nil {
            if !condition.wait(until: deadline), result == nil {
                timedOut = true
                throw AVFoundationAudioRecorder.RecorderError.inputStartupTimedOut
            }
        }
        return try result!.get()
    }
}
