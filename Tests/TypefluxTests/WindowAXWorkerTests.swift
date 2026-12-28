import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import Typeflux

struct WindowAXWorkerTests {
    private let screen = CGRect(x: 0, y: 0, width: 1_000, height: 800)
    private let original = CGRect(x: 90, y: 70, width: 410, height: 300)

    @Test func restoringTallWindowShrinksBeforeMovingAndGrowing() throws {
        let visible = CGRect(x: 0, y: 30, width: 1_000, height: 1_512)
        let screens = [WindowLayout.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1_000, height: 1_600),
                                           visible: visible)]
        let original = CGRect(x: 150, y: 393, width: 490, height: 497)
        let fake = FakeAccess()
        fake.windows = [11: original]
        fake.focus = [1: 11]
        let worker = WindowAXWorker(access: fake)
        let options = WindowLayout.Options(gap: 12, repeatMode: .cycle, fromShortcut: true)
        for _ in 0..<3 {
            try #require(worker.perform(.leftHalf, invocation: .shortcut(1), screens: screens, options: options))
        }
        // AppKit rounds the width of the third to the nearest point.
        fake.windows[11]?.size.width = 317
        #expect(fake.windows[11] == CGRect(x: 12, y: 42, width: 317, height: 1_488))
        fake.writes.removeAll()

        #expect(worker.perform(.restore, invocation: .shortcut(1), screens: screens, options: options))
        #expect(fake.writes.map(\.value) == [.size(CGSize(width: 317, height: 497)), .position(original.origin),
                                             .size(original.size)])
        #expect(fake.writes.allSatisfy { visible.contains($0.frame) })
        #expect(fake.windows[11] == original)
    }

    @Test func maximizingSmallWindowMovesBeforeGrowing() {
        let fake = FakeAccess()
        fake.windows = [11: CGRect(x: 790, y: 650, width: 180, height: 115)]
        fake.focus = [1: 11]
        let worker = WindowAXWorker(access: fake)
        let expected = screen.insetBy(dx: 20, dy: 20)

        #expect(run(worker, .maximize, .shortcut(1)))
        #expect(fake.writes.map(\.value) == [.position(expected.origin), .size(expected.size)])
        #expect(fake.writes.allSatisfy { screen.contains($0.frame) })
        #expect(fake.windows[11] == expected)
    }

    @Test func movingToSmallerScreenReappliesSizeAndRealignsAfterClamping() throws {
        let second = CGRect(x: 1_000, y: 0, width: 700, height: 600)
        let screens = [WindowLayout.Screen(id: 1, frame: screen, visible: screen),
                       WindowLayout.Screen(id: 2, frame: second, visible: second)]
        let fake = FakeAccess()
        fake.windows = [11: original]
        fake.focus = [1: 11]
        fake.destinationBoundary = second.minX
        fake.sizeOnDisplayChange = CGSize(width: 300, height: 540)
        let worker = WindowAXWorker(access: fake)
        let options = WindowLayout.Options(gap: 20, repeatMode: .cycle, fromShortcut: true)
        #expect(worker.perform(.rightHalf, invocation: .shortcut(1), screens: screens, options: options))
        fake.minimumWidth = 350
        fake.writes.removeAll()

        #expect(worker.perform(.nextDisplay, invocation: .shortcut(1), screens: screens, options: options))
        try #require(fake.writes.map(\.value) == [.size(CGSize(width: 320, height: 560)),
                                             .position(CGPoint(x: 1_360, y: 20)),
                                             .size(CGSize(width: 320, height: 560)),
                                             .position(CGPoint(x: 1_330, y: 20))])
        #expect(fake.writes[1].frame.width == 300)
        #expect(fake.writes[1].frame.height == 540)
        #expect(fake.writes[2].frame == CGRect(x: 1_360, y: 20, width: 350, height: 560))
        #expect(fake.windows[11] == CGRect(x: 1_330, y: 20, width: 350, height: 560))
    }

    @Test func matchingOriginOrSizeDoesNotWriteThatAttribute() {
        let fake = FakeAccess()
        let origin = CGPoint(x: 20, y: 20)
        let size = CGSize(width: 470, height: 760)
        fake.windows = [11: CGRect(origin: origin, size: original.size),
                        22: CGRect(origin: CGPoint(x: 180, y: 30), size: size)]
        fake.focus = [1: 11, 2: 22]
        let worker = WindowAXWorker(access: fake)

        #expect(run(worker, .leftHalf, .shortcut(1)))
        #expect(fake.writes.map(\.value) == [.size(size)])
        fake.writes.removeAll()
        #expect(run(worker, .leftHalf, .shortcut(2)))
        #expect(fake.writes.map(\.value) == [.position(origin)])
    }

    @Test func launcherUsesCapturedWindowAndShortcutResolvesCurrentFocus() {
        let fake = FakeAccess()
        fake.windows = [11: original, 22: original, 33: original]
        fake.focus = [1: 11, 2: 22]
        let worker = WindowAXWorker(access: fake)
        let token = UUID()
        worker.capture(token, pid: 1)
        fake.focus[1] = 33

        #expect(run(worker, .leftHalf, .launcher(token)))
        #expect(fake.windows[11] == CGRect(x: 20, y: 20, width: 470, height: 760))
        #expect(fake.windows[33] == original)
        #expect(fake.windows[22] == original)
        #expect(run(worker, .rightHalf, .shortcut(2)))
        #expect(fake.windows[22] == CGRect(x: 510, y: 20, width: 470, height: 760))
        #expect(fake.lookups == [1, 2])

        #expect(run(worker, .restore, .launcher(token)))
        #expect(fake.windows[11] == original)
        #expect(!run(worker, .restore, .launcher(token)))
        #expect(!run(worker, .leftHalf, .launcher(UUID())))
    }

    @Test func readbackRealignsClampedSizeAndRestoresEnhancedAccessibility() {
        let fake = FakeAccess()
        fake.focus = [1: 11]
        fake.windows = [11: original]
        fake.minimumWidth = 600
        fake.enhanced = true
        let worker = WindowAXWorker(access: fake)

        #expect(run(worker, .rightHalf, .shortcut(1)))
        #expect(fake.writes.map(\.value) == [.position(CGPoint(x: 510, y: 20)),
                                             .size(CGSize(width: 470, height: 760)),
                                             .position(CGPoint(x: 380, y: 20))])
        #expect(fake.windows[11] == CGRect(x: 380, y: 20, width: 600, height: 760))
        #expect(fake.frameReads == 4)
        #expect(fake.enhancedWrites == [false, true])
    }

    @Test func aRejectedResizeCanStillRestoreTheOriginalPosition() {
        let fake = FakeAccess()
        fake.focus = [1: 11]
        fake.windows = [11: original]
        fake.canResize = false
        let worker = WindowAXWorker(access: fake)

        #expect(!run(worker, .rightHalf, .shortcut(1)))
        #expect(fake.windows[11] == CGRect(x: 570, y: 20, width: 410, height: 300))
        fake.writes.removeAll()
        #expect(run(worker, .restore, .shortcut(1)))
        #expect(fake.writes.map(\.value) == [.position(original.origin)])
        #expect(fake.windows[11] == original)
    }

    @Test func missingAndFullScreenWindowsAreNeverWritten() {
        let fake = FakeAccess()
        fake.focus = [1: 11, 2: 22]
        fake.windows = [11: original]
        fake.fullScreen = [11]
        let worker = WindowAXWorker(access: fake)

        #expect(!run(worker, .leftHalf, .shortcut(nil)))
        #expect(!run(worker, .leftHalf, .shortcut(3)))
        #expect(!run(worker, .leftHalf, .shortcut(2)))
        #expect(!run(worker, .leftHalf, .shortcut(1)))
        #expect(fake.writes.isEmpty)
        #expect(fake.enhancedWrites.isEmpty)
    }

    private func run(_ worker: WindowAXWorker<FakeAccess>, _ action: WindowAction,
                     _ invocation: WindowInvocation) -> Bool {
        worker.perform(action, invocation: invocation, screens: [.init(id: 1, frame: screen, visible: screen)],
                       options: .init(gap: 20, repeatMode: .cycle, fromShortcut: invocation.isShortcut))
    }

    private final class FakeAccess: WindowAccessibility {
        struct Write {
            enum Value: Equatable {
                case position(CGPoint)
                case size(CGSize)
            }

            let value: Value
            let frame: CGRect
        }

        var windows: [Int: CGRect] = [:]
        var focus: [pid_t: Int] = [:]
        var fullScreen: Set<Int> = []
        var minimumWidth: CGFloat = 0
        var canResize = true
        var destinationBoundary: CGFloat = .infinity
        var sizeOnDisplayChange: CGSize = .zero
        var enhanced = false
        var lookups: [pid_t] = []
        var writes: [Write] = []
        var enhancedWrites: [Bool] = []
        var frameReads = 0

        func focusedWindow(pid: pid_t) -> (application: Int, window: Int)? {
            lookups.append(pid)
            return focus[pid].map { (Int(pid), $0) }
        }

        func frame(_ window: Int) -> CGRect? {
            frameReads += 1
            return windows[window]
        }

        func isFullScreen(_ window: Int) -> Bool { fullScreen.contains(window) }
        func isEnhanced(_ application: Int) -> Bool { enhanced }

        func setEnhanced(_ enabled: Bool, on application: Int) -> Bool {
            enhanced = enabled
            enhancedWrites.append(enabled)
            return true
        }

        func setPosition(_ position: CGPoint, on window: Int) -> Bool {
            guard var frame = windows[window] else { return false }
            if frame.minX < destinationBoundary, position.x >= destinationBoundary {
                frame.size = sizeOnDisplayChange
            }
            frame.origin = position
            windows[window] = frame
            writes.append(Write(value: .position(position), frame: frame))
            return true
        }

        func setSize(_ size: CGSize, on window: Int) -> Bool {
            guard var frame = windows[window] else { return false }
            if canResize {
                frame.size = CGSize(width: max(size.width, minimumWidth), height: size.height)
                windows[window] = frame
            }
            writes.append(Write(value: .size(size), frame: frame))
            return canResize
        }
    }
}
