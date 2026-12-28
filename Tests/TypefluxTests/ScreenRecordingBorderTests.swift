import AppKit
import AVFoundation
import Testing
@testable import Typeflux

@Suite("Recording border stays outside captured pixels", .exclusiveUIState)
@MainActor
struct ScreenRecordingBorderTests {

    private static func checkEveryFrame(_ url: URL) async throws -> Int {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        #expect(reader.startReading())
        var count = 0
        var contaminated = 0
        while let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) {
            count += 1
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            if let data = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) {
                let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                for y in 0 ..< height {
                    for x in 0 ..< width where x < 8 || y < 8 || x >= width - 8 || y >= height - 8 {
                        let offset = y * stride + x * 4
                        if data[offset + 2] > 80 || data[offset + 1] < 150 {
                            contaminated += 1
                        }
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        #expect(reader.status == .completed)
        #expect(contaminated == 0, "Every frame edge must contain only the green page, without red/orange borders")
        return count
    }
}
