import AppKit
import Testing
@testable import Typeflux

@Suite("Screenshot window exclusions", .exclusiveUIState)
@MainActor
struct ScreenshotCaptureWindowPolicyTests {
    private let frame = CGRect(x: 200, y: 200, width: 240, height: 180)

    init() {
        _ = NSApplication.shared
    }

    @Test func `window IDs outside the Quartz range are ignored`() {
        for number in [Int.min, -1, 0, Int(UInt32.max) + 1, Int.max] {
            #expect(ScreenshotCaptureWindowPolicy.captureWindowID(number) == nil)
        }
        #expect(ScreenshotCaptureWindowPolicy.captureWindowID(1) == 1)
        #expect(ScreenshotCaptureWindowPolicy.captureWindowID(Int(UInt32.max)) == UInt32.max)
    }

}

extension ScreenshotCaptureWindowPolicyTests {

    @Test func recordingCanSelectSmallOwnAppPopupsAndCapsules() {
        let layer = NSWindow.Level.statusBar.rawValue
        #expect(ScreenRecordingCoordinator.isSelectableWindow(layer: layer, size: CGSize(width: 180, height: 32),
                                                              isOwnApplication: true))
        #expect(!ScreenRecordingCoordinator.isSelectableWindow(layer: layer, size: CGSize(width: 180, height: 32),
                                                               isOwnApplication: false))
        #expect(ScreenRecordingCoordinator.isSelectableWindow(layer: 0, size: CGSize(width: 300, height: 200),
                                                              isOwnApplication: false))
        #expect(!ScreenRecordingCoordinator.isSelectableWindow(layer: 0, size: CGSize(width: 50, height: 50),
                                                               isOwnApplication: false))
        for size in [CGSize.zero, CGSize(width: -1, height: 10), CGSize(width: 10, height: 0),
                     CGSize(width: CGFloat.infinity, height: 10), CGSize(width: 10, height: CGFloat.nan)] {
            #expect(!ScreenRecordingCoordinator.isSelectableWindow(layer: layer, size: size, isOwnApplication: true))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TYPEFLUX_REAL_SCREEN_CAPTURE_TESTS"] == "1"))
    func progressiveNativeCaptureReportsFirstScreenLatency() async throws {
        try #require(CGPreflightScreenCaptureAccess())
        let displays = try ScreenCaptureContent.activeDisplays()
        let preferred = try #require(displays.last?.id)
        let start = ContinuousClock.now
        var received: [CGDirectDisplayID] = []
        let result = try await ScreenCaptureService().progressiveSnapshot(preferredDisplayID: preferred,
                                                                          expectedDisplayIDs: []) { part in
            received.append(contentsOf: part.displays.map(\.id))
            print("PROGRESSIVE_CAPTURE displays=\(received.count) elapsed=\(start.duration(to: .now))")
        }
        #expect(received.first == preferred)
        #expect(Set(received) == Set(displays.map(\.id)))
        #expect(result.displays.map(\.id) == received)
    }
}
