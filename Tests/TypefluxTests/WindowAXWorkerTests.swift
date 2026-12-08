import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import Typeflux

struct WindowAXWorkerTests {
    private let screen = CGRect(x: 0, y: 0, width: 1_000, height: 800)
    private let original = CGRect(x: 90, y: 70, width: 410, height: 300)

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
        #expect(fake.positions == [CGPoint(x: 510, y: 20), CGPoint(x: 380, y: 20)])
        #expect(fake.windows[11] == CGRect(x: 380, y: 20, width: 600, height: 760))
        #expect(fake.frameReads == 3)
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
        #expect(run(worker, .restore, .shortcut(1)))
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
        #expect(fake.positions.isEmpty)
        #expect(fake.sizeWrites == 0)
        #expect(fake.enhancedWrites.isEmpty)
    }

    private func run(_ worker: WindowAXWorker<FakeAccess>, _ action: WindowAction,
                     _ invocation: WindowInvocation) -> Bool {
        worker.perform(action, invocation: invocation, screens: [.init(id: 1, frame: screen, visible: screen)],
                       options: .init(gap: 20, repeatMode: .cycle, fromShortcut: invocation.isShortcut))
    }

    private final class FakeAccess: WindowAccessibility {
        var windows: [Int: CGRect] = [:]
        var focus: [pid_t: Int] = [:]
        var fullScreen: Set<Int> = []
        var minimumWidth: CGFloat = 0
        var canResize = true
        var enhanced = false
        var lookups: [pid_t] = []
        var positions: [CGPoint] = []
        var enhancedWrites: [Bool] = []
        var frameReads = 0
        var sizeWrites = 0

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
            positions.append(position)
            windows[window]?.origin = position
            return true
        }

        func setSize(_ size: CGSize, on window: Int) -> Bool {
            sizeWrites += 1
            guard canResize else { return false }
            windows[window]?.size = CGSize(width: max(size.width, minimumWidth), height: size.height)
            return true
        }
    }
}
