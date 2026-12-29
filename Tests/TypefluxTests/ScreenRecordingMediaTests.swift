import AVFoundation
import ScreenCaptureKit
import ImageIO
import Testing
@testable import Typeflux

/// Real codecs with synthetic media: no screen, microphone or camera permission required.
@Suite("Screen recording media")
struct ScreenRecordingMediaTests {
    static func videoSample(at seconds: Double, width: Int = 160, height: Int = 120,
                            gray: UInt8 = 128) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        #expect(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                    [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer) ==
                kCVReturnSuccess)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), Int32(gray), CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        var format: CMVideoFormatDescription?
        #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels,
                                                             formatDescriptionOut: &format) == noErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 60000),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        #expect(try CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil,
            imageBuffer: pixels,
            formatDescription: #require(format),
            sampleTiming: &timing,
            sampleBufferOut: &sample
        ) == noErr)
        return try #require(sample)
    }

    static func audioSample(at seconds: Double, frequency: Double = 440, rate: Double = 48000,
                            channels: Int = 2) throws -> CMSampleBuffer {
        let frames = Int(rate / 10)
        let stride = channels * 4
        var description = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                                      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                      mBytesPerPacket: UInt32(stride), mFramesPerPacket: 1,
                                                      mBytesPerFrame: UInt32(stride),
                                                      mChannelsPerFrame: UInt32(channels),
                                                      mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        #expect(CMAudioFormatDescriptionCreate(
            allocator: nil,
            asbd: &description,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &format
        ) == noErr)
        var block: CMBlockBuffer?
        #expect(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: frames * stride,
                                                   blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                   dataLength: frames * stride,
                                                   flags: 0, blockBufferOut: &block) == noErr)
        let bytes = try #require(block)
        var data = [Float](repeating: 0, count: frames * channels)
        for frame in 0 ..< frames {
            let value = Float(sin(Double(frame) / rate * frequency * 2 * .pi) * 0.2)
            for channel in 0 ..< channels {
                data[frame * channels + channel] = value
            }
        }
        #expect(CMBlockBufferReplaceDataBytes(with: &data, blockBuffer: bytes, offsetIntoDestination: 0,
                                              dataLength: frames * stride) == noErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
                                        presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 60000),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        #expect(try CMSampleBufferCreateReady(allocator: nil, dataBuffer: bytes, formatDescription: #require(format),
                                              sampleCount: frames, sampleTimingEntryCount: 1,
                                              sampleTimingArray: &timing,
                                              sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                              sampleBufferOut: &sample) ==
                noErr)
        return try #require(sample)
    }

    @Test func `retiming preserves audio duration`() throws {
        let sample = try Self.audioSample(at: 100)
        let retimed = try ScreenRecordingWriter.retimed(sample, to: CMTime(seconds: 2.5, preferredTimescale: 600))
        #expect(retimed.presentationTimeStamp.seconds == 2.5)
        #expect(retimed.duration == sample.duration)
        #expect(CMSampleBufferGetNumSamples(retimed) == 4800)
    }
}

extension ScreenRecordingMediaTests {
}
