import CoreGraphics
import Testing
@testable import Typeflux

struct WindowLayoutTests {
    private let source = WindowLayout.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 900),
                                             visible: CGRect(x: 0, y: 30, width: 1200, height: 840))
    private let portrait = WindowLayout.Screen(id: 2, frame: CGRect(x: 1200, y: -120, width: 720, height: 1080),
                                               visible: CGRect(x: 1200, y: -90, width: 720, height: 1050))
    private let original = CGRect(x: 150, y: 130, width: 420, height: 360)

    @Test func designOrderCoversEveryAction() {
        #expect(WindowAction.groups.flatMap { $0 } == WindowAction.allCases)
        #expect(WindowAction.groups.map(\.count) == [4, 4, 5, 4, 2])
    }

    @Test func halvesWithGapAndMinimumSizeKeepTheirEdges() {
        let (target, anchor) = WindowLayout.placement(.bottomRight, visible: source.visible, current: original,
                                                       fraction: 0.5, gap: 20)
        #expect(target == CGRect(x: 610, y: 460, width: 570, height: 390))
        let size = CGSize(width: 640, height: 480)
        let aligned = WindowLayout.alignedOrigin(target: target, actual: size, anchor: anchor)
        #expect(aligned.x + size.width == target.maxX)
        #expect(aligned.y + size.height == target.maxY)
    }

    @Test(arguments: [WindowAction.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds])
    func thirdsFollowTheLongAxis(action: WindowAction) {
        let normal = action.region()
        let rotated = action.region(portrait: true)
        #expect(rotated.minX == 0 && rotated.width == 1)
        #expect(rotated.minY == normal.minX && rotated.height == normal.width)
        let (placed, _) = WindowLayout.placement(action, visible: portrait.visible, current: original,
                                                fraction: 0.5, gap: 0)
        #expect(abs(placed.height - rotated.height * portrait.visible.height) < 0.01)
    }

    @Test func maximizeAlmostMaximizeAndCenterUseVisibleArea() {
        let visible = source.visible
        let maximized = WindowLayout.placement(.maximize, visible: visible, current: original, fraction: 0.5, gap: 0)
        #expect(maximized.0 == visible)
        let almost = WindowLayout.placement(.almostMaximize, visible: visible, current: original,
                                            fraction: 0.5, gap: 20)
        #expect(almost.0 == visible.insetBy(dx: 60, dy: 42))
        let centered = WindowLayout.placement(.center, visible: visible, current: original, fraction: 0.5, gap: 0)
        #expect(centered.0.size == original.size)
        #expect(centered.0.midX == visible.midX && centered.0.midY == visible.midY)
    }

    @Test func threeCycleSizesAndRestorePreserveTheFirstFrame() throws {
        var frame = original
        var history: WindowLayout.History?
        for expected in [600.0, 800.0, 400.0, 600.0] {
            (frame, history) = try move(plan(.leftHalf, frame, history))
            #expect(abs(frame.width - expected) < 0.01)
        }
        let (restored, cleared) = try move(plan(.restore, frame, history))
        #expect(restored == original && cleared == nil)
        #expect(plan(.restore, frame, nil) == nil)
    }

    @Test func manualMovementStartsANewRestoreRecordAndSearchDoesNotCycle() throws {
        let (frame, history) = try move(plan(.leftHalf, original, nil))
        let (searched, _) = try move(plan(.leftHalf, frame, history, shortcut: false))
        #expect(searched == frame)
        let manual = frame.offsetBy(dx: 67, dy: 27)
        let (next, updated) = try move(plan(.rightHalf, manual, history))
        let (restored, _) = try move(plan(.restore, next, updated))
        #expect(restored == manual)
    }

    @Test func displayRepeatUsesOppositeEdgeAndNoChangeModeDoesNotWrite() throws {
        let (frame, history) = try move(plan(.leftHalf, original, nil))
        let (adjacent, moved) = try move(plan(.leftHalf, frame, history, repeatMode: .display))
        #expect(adjacent.maxX == portrait.visible.maxX && moved?.layout == .rightHalf)
        let (continued, _) = try move(plan(.leftHalf, adjacent, moved, repeatMode: .display))
        #expect(continued.minX == portrait.visible.minX)
        guard case .unchanged? = plan(.leftHalf, frame, history, repeatMode: .none) else {
            Issue.record("Expected the repeat to leave the frame unchanged")
            return
        }
    }

    @Test func crossDisplayKeepsLayoutOrUsesRelativePosition() throws {
        let (frame, history) = try move(plan(.lastThird, original, nil))
        let (tiled, tiledHistory) = try move(plan(.nextDisplay, frame, history))
        #expect(tiled.width == portrait.visible.width && tiled.maxY == portrait.visible.maxY)
        #expect(tiledHistory?.layout == .lastThird)
        let (floating, floatingHistory) = try move(plan(.previousDisplay, original, nil))
        #expect(floating == CGRect(x: 1290, y: 35, width: 420, height: 360))
        #expect(floatingHistory?.layout == nil)
        let (cycledDisplay, _) = try move(plan(.previousDisplay, floating, floatingHistory, repeatMode: .none))
        #expect(source.visible.contains(cycledDisplay))
        let one = WindowLayout.plan(.nextDisplay, frame: original, screens: [source], history: nil,
                                    options: .init(gap: 0, repeatMode: .cycle, fromShortcut: false))
        guard case .unchanged? = one else {
            Issue.record("Expected a no-op on one display")
            return
        }
    }

    private func plan(_ action: WindowAction, _ frame: CGRect, _ history: WindowLayout.History?,
                      repeatMode: WindowShortcutRepeat = .cycle, shortcut: Bool = true) -> WindowLayout.Decision? {
        WindowLayout.plan(action, frame: frame, screens: [portrait, source], history: history,
                          options: .init(gap: 0, repeatMode: repeatMode, fromShortcut: shortcut))
    }

    private func move(_ decision: WindowLayout.Decision?) throws -> (CGRect, WindowLayout.History?) {
        let decision = try #require(decision)
        guard case let .move(frame, _, plannedHistory) = decision else {
            throw UnexpectedDecision()
        }
        var history = plannedHistory
        history?.actual = frame
        return (frame, history)
    }

    private struct UnexpectedDecision: Error {}
}
