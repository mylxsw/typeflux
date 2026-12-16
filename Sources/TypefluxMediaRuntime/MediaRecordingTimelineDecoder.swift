import AVFoundation
import TypefluxMediaProtocol

/// Read-only, batch timeline extraction. No playback or capture devices.
public enum MediaRecordingTimelineDecoder {
    public static func decode(_ request: MediaRequest, directory: URL) async throws -> MediaResponse {
        try request.validate()
        guard request.operation.isRecordingAnalysis else { throw MediaFailure.invalidProtocol }
        let input = directory.appendingPathComponent("input")
        let attributes = try FileManager.default.attributesOfItem(atPath: input.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let bytes = attributes[.size] as? NSNumber, bytes.int64Value > 0,
              bytes.int64Value <= MediaRecordingTimeline.inputBytes else { throw MediaFailure.tooLarge }
        if request.operation == .recordingMetadata {
            try checkMovieBoxes(input, length: bytes.uint64Value)
        }
        let hinted = directory.appendingPathComponent("timeline.mov")
        try FileManager.default.linkItem(at: input, to: hinted)
        defer { try? FileManager.default.removeItem(at: hinted) }
        let asset = AVURLAsset(url: hinted, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        return try await withTaskCancellationHandler {
            let duration = try await asset.load(.duration).seconds
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaFailure.unreadable }
            let size = try await track.load(.naturalSize)
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
                  size.width <= 8192, size.height <= 8192, size.width * size.height <= 16_777_216 else { throw MediaFailure.tooLarge }
            let transformed = CGRect(origin: .zero, size: size).applying(try await track.load(.preferredTransform)).size
            let fps = try await track.load(.nominalFrameRate)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            var result = MediaRecordingTimeline(duration: duration, width: abs(transformed.width), height: abs(transformed.height),
                fps: fps, rasters: [], audio: audioTracks.isEmpty ? .absent : .unavailable)
            result.audioTrackCount = audioTracks.count
            try result.validate(metadataOnly: true)
            if request.operation == .recordingMetadata {
                try checkCompressedSample(asset, track: track)
                var response = MediaResponse(id: request.id)
                response.timeline = result
                return response
            }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 200, height: 120)
            defer { generator.cancelAllCGImageGeneration() }
            let start = try await videoStart(track, duration: duration)
            for index in 0..<10 {
                try Task.checkCancellation()
                let offset = CMTime(seconds: (duration - start.seconds) * Double(index) / 10, preferredTimescale: 600)
                let image = try generator.copyCGImage(at: start + offset, actualTime: nil)
                guard image.width <= 200, image.height <= 120 else { throw MediaFailure.tooLarge }
                result.rasters.append(try MediaPreviewDecoder.write(image, index: index, page: nil, directory: directory))
            }
            do {
                if !audioTracks.isEmpty {
                    (result.waveform, result.tracks) = try waveform(asset, tracks: audioTracks, duration: duration)
                    result.audio = .available
                }
            } catch {
                try Task.checkCancellation()
                // A partial scan is never presented as the whole recording or as silence.
                result.waveform = []; result.tracks = []; result.audio = .unavailable
            }
            try Task.checkCancellation()
            var response = MediaResponse(id: request.id); response.timeline = result
            try response.validate(for: request)
            return response
        } onCancel: { asset.cancelLoading() }
    }

    /// The track range includes leading empty edits. Only a nonempty segment has video samples.
    static func videoStart(_ track: AVAssetTrack, duration: Double) async throws -> CMTime {
        let segments = try await track.load(.segments)
        let start: CMTime
        if let segment = segments.first(where: { !$0.isEmpty }) {
            start = segment.timeMapping.target.start
        } else {
            start = try await track.load(.timeRange).start
        }
        guard start.seconds.isFinite, start.seconds < duration else { throw MediaFailure.unreadable }
        return max(.zero, start)
    }

    /// A readable header and first sample can survive a truncated media-data box.
    /// Check declared top-level extents without loading the media payload.
    private static func checkMovieBoxes(_ url: URL, length: UInt64) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var offset: UInt64 = 0
        var hasMovie = false, hasMedia = false
        for _ in 0..<1024 {
            if offset == length { break }
            try Task.checkCancellation()
            try file.seek(toOffset: offset)
            guard let header = try file.read(upToCount: 8), header.count == 8 else { throw MediaFailure.unreadable }
            var size = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            var headerSize: UInt64 = 8
            if size == 1 {
                guard let extended = try file.read(upToCount: 8), extended.count == 8 else { throw MediaFailure.unreadable }
                size = extended.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                headerSize = 16
            } else if size == 0 {
                size = length - offset
            }
            guard size >= headerSize, size <= length - offset else { throw MediaFailure.unreadable }
            if size > headerSize {
                hasMovie = hasMovie || header.suffix(4).elementsEqual("moov".utf8)
                hasMedia = hasMedia || header.suffix(4).elementsEqual("mdat".utf8)
            }
            offset += size
        }
        guard offset == length, hasMovie, hasMedia else { throw MediaFailure.unreadable }
    }

    /// Confirm the container references media bytes without starting a codec.
    private static func checkCompressedSample(_ asset: AVAsset, track: AVAssetTrack) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaFailure.unreadable }
        reader.add(output)
        defer { reader.cancelReading() }
        try Task.checkCancellation()
        guard reader.startReading() else { throw MediaFailure.unreadable }
        for _ in 0..<32 {
            try Task.checkCancellation()
            guard let sample = output.copyNextSampleBuffer() else { break }
            if CMSampleBufferGetNumSamples(sample) > 0, CMSampleBufferGetTotalSampleSize(sample) > 0 { return }
        }
        throw MediaFailure.unreadable
    }

    /// Returns the combined peaks plus one series per track; the PCM budget covers all tracks together.
    private static func waveform(_ asset: AVAsset, tracks: [AVAssetTrack], duration: Double) throws -> ([Float], [[Float]]) {
        var accumulator = MediaRecordingPeaks(duration: duration)
        var perTrack: [[Float]] = []
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        for track in tracks {
            var single = MediaRecordingPeaks(duration: duration)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw MediaFailure.unreadable }
            reader.add(output)
            guard reader.startReading() else { throw MediaFailure.unreadable }
            defer { reader.cancelReading() }
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline,
                      let block = CMSampleBufferGetDataBuffer(sample) else { throw MediaFailure.unavailable }
                let length = CMBlockBufferGetDataLength(block)
                try accumulator.admit(bytes: length)
                var values = [Float](repeating: 0, count: length / 4)
                let status = values.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
                }
                guard status == kCMBlockBufferNoErr else { throw MediaFailure.unreadable }
                try accumulator.append(values, time: sample.presentationTimeStamp.seconds)
                try single.append(values, time: sample.presentationTimeStamp.seconds)
            }
            guard reader.status == .completed else { throw MediaFailure.unreadable }
            perTrack.append(single.peaks)
        }
        return (accumulator.peaks, perTrack)
    }
}

/// Same absolute peak/buffer timestamp semantics as the recording meter, across all tracks.
public struct MediaRecordingPeaks {
    public private(set) var peaks = [Float](repeating: 0, count: 160)
    private let duration: Double
    private var bytes = 0
    public init(duration: Double) { self.duration = duration }
    public mutating func admit(bytes: Int) throws {
        guard bytes > 0, bytes <= 4 * 1024 * 1024, bytes % 4 == 0,
              self.bytes <= MediaRecordingTimeline.pcmBytes - bytes else { throw MediaFailure.tooLarge }
        self.bytes += bytes
    }
    public mutating func append(_ values: [Float], time: Double) throws {
        guard duration.isFinite, duration > 0, duration <= 86_400, time.isFinite,
              time >= 0, time <= duration, values.count <= 1024 * 1024 else { throw MediaFailure.unreadable }
        let bin = min(159, Int(time / duration * 160))
        let peak = values.reduce(Float(0)) { max($0, $1.isFinite ? min(1, abs($1)) : 0) }
        peaks[bin] = max(peaks[bin], peak)
    }
}
