import AppKit
import AVFoundation
import Testing
@testable import Typeflux

@Suite("Screen recording export and capture controls", .exclusiveUIState)
@MainActor
struct ScreenRecordingVisualTests {
    final class Devices: ScreenRecordingDevicePreviewing {
        let session = AVCaptureSession()
        var level: Float {
            0.45
        }

        var stops = 0
        func authorizationStatus(for _: AVMediaType) -> AVAuthorizationStatus {
            .authorized
        }

        func configure(camera _: Bool, microphone _: Bool) async {}
        func stop() async {
            stops += 1
        }
    }

    @Test func fullLengthGIFFailsExportAfterTrimReset() async throws {
        let fixture = ScreenRecordingCoordinatorTests.Fixture()
        await fixture.setup()
        fixture.model.options.systemAudio = true
        fixture.model.options.microphone = true
        fixture.engine.movie = Self.reviewMovie
        fixture.model.options.countdown = 0
        fixture.model.start()
        await fixture.model.pendingTask?.value
        fixture.model.stop()
        await fixture.model.pendingTask?.value
        for _ in 0 ..< 100 where fixture.model.media.thumbnails.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        fixture.model.setTrimStart(1.8)
        fixture.model.setTrimEnd(15.2)
        fixture.model.options.format = .gif
        fixture.model.resetTrim()
        #expect(!fixture.model.canExport)
        await fixture.clean()
    }

    @Test func `GIF keeps the elapsed duration when it exceeds the limit`() async throws {
        let fixture = ScreenRecordingCoordinatorTests.Fixture()
        await fixture.setup()
        fixture.model.options.framesPerSecond = 15
        fixture.model.options.format = .gif
        fixture.engine.seconds = 26
        fixture.model.options.countdown = 0
        fixture.model.start(); await fixture.model.pendingTask?.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(fixture.model.elapsed == 26)
        await fixture.clean()
    }

    @Test func `recording controls stay excluded from capture and are cleaned up`() async throws {
        let fixture = ScreenRecordingCoordinatorTests.Fixture()
        let devices = Devices()
        let presenter = ScreenRecordingWindowController(preview: devices)
        await fixture.setup()
        presenter.show(fixture.model)
        fixture.model.select(ScreenRecordingChoice(
            id: "region",
            title: "Region",
            target: .region(displayID: 1, rect: CGRect(x: 100, y: 100, width: 560, height: 340)),
            frame: CGRect(x: 100, y: 100, width: 560, height: 340)
        ))
        #expect(try ScreenshotCaptureWindowPolicy.excludes(#require(presenter.window)))
        #expect(presenter.selectionPanels.allSatisfy(ScreenshotCaptureWindowPolicy.excludes))
        #expect(!presenter.selectionPanels.isEmpty)
        presenter.outline(fixture.model.selectedSource?.target)
        #expect(try ScreenshotCaptureWindowPolicy.excludes(#require(presenter.border)))
        #expect(presenter.border?.ignoresMouseEvents == true)
        fixture.model.options.countdown = 0
        fixture.model.start()
        await fixture.model.pendingTask?.value
        try await Task.sleep(for: .milliseconds(150))
        #expect(presenter.selectionPanels.isEmpty)
        let controls = try #require(presenter.window)
        fixture.model.togglePause()
        try await Task.sleep(for: .milliseconds(100))
        #expect((presenter.border?.contentView as? ScreenRecordingBorderView)?.paused == true)
        fixture.model.togglePause()
        try await Task.sleep(for: .milliseconds(100))
        #expect(presenter.window === controls)
        presenter.indicator("Ⅱ 00:01"); presenter.indicator(nil)
        fixture.model.stop()
        await fixture.model.pendingTask?.value
        try await Task.sleep(for: .milliseconds(120))
        fixture.model.cancel()
        await fixture.model.pendingTask?.value
        presenter.hide()
        await presenter.deviceTask?.value
        #expect(devices.stops > 0)
        await fixture.clean()
    }

    static func reviewMovie(_ url: URL) async throws {
        var options = ScreenRecordingOptions()
        options.systemAudio = true
        let writer = try ScreenRecordingWriter(url: url, size: ScreenshotSnapshotSupport.screenSize, options: options)
        let image = ScreenshotSnapshotSupport.sampleScreen()
        for index in 0 ..< 12 {
            let time = 100 + Double(index) * 3
            let sample = try ScreenRecordingMediaTests.videoSample(at: time, width: image.width, height: image.height)
            let buffer = try #require(CMSampleBufferGetImageBuffer(sample))
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = try #require(CGContext(
                data: CVPixelBufferGetBaseAddress(buffer),
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            ))
            context.draw(image, in: CGRect(origin: .zero, size: ScreenshotSnapshotSupport.screenSize))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            writer.offer(sample, track: .screen, hostTime: time)
            try writer.offer(ScreenRecordingMediaTests.audioSample(at: time), track: .systemAudio, hostTime: time)
            _ = await writer.elapsed(at: time)
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await writer.finish(at: 138.6)
    }
}
