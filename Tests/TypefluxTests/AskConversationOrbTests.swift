import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask conversation orb", .exclusiveUIState)
@MainActor
struct AskConversationOrbTests {

    @Test func listensOnlyToTheNewConversation() {
        #expect(AskEmptyStateOrb.listening(phase: .listening, context: "chat:new"))
        #expect(!AskEmptyStateOrb.listening(phase: .listening, context: "launcher"))
        #expect(!AskEmptyStateOrb.listening(phase: .transcribing, context: "chat:new"))
        #expect(!AskEmptyStateOrb.listening(phase: .idle, context: nil))
    }

    @Test func nativeAnimationStopsWhenHiddenAndReusesItsTimerWhileVisible() async {
        let window = OrbVisibilityTestWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = AskOrbAnimation.DropView(frame: CGRect(x: 0, y: 0, width: 176, height: 176))
        view.configure(size: 88, listening: false, palette: .brand, colorScheme: .dark)
        window.contentView = view
        await drainVisibilityUpdates()
        #expect(view.timer == nil)
        window.reportedVisible = true
        window.reportedOcclusion = [.visible]
        postVisibility(window)
        await drainVisibilityUpdates()
        let timer = view.timer
        #expect(timer?.isValid == true)
        #expect(timer?.timeInterval == 1.0 / 30)
        view.configure(size: 88, listening: true, palette: .brand, colorScheme: .dark)
        postVisibility(window)
        await drainVisibilityUpdates()
        #expect(view.timer === timer)
        window.reportedOcclusion = []
        postVisibility(window)
        await drainVisibilityUpdates()
        #expect(view.timer == nil && timer?.isValid == false)
        window.reportedOcclusion = [.visible]
        postVisibility(window)
        await drainVisibilityUpdates()
        #expect(view.timer?.isValid == true)
        window.contentView = nil
        await drainVisibilityUpdates()
        #expect(view.timer == nil)
    }

    @Test func visibilityFollowsOcclusionHidingAndWindowDetachment() async {
        let window = OrbVisibilityTestWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = AskOrbVisibility.VisibilityView()
        var changes: [Bool] = []
        view.onChange = { changes.append($0) }
        window.contentView = view
        await drainVisibilityUpdates()
        #expect(changes == [false])

        window.reportedVisible = true
        window.reportedOcclusion = [.visible]
        postVisibility(window)
        await drainVisibilityUpdates()
        #expect(changes == [false, true])
        #expect(view.hitTest(.zero) == nil)
        postVisibility(window)
        await drainVisibilityUpdates()
        #expect(changes == [false, true])

        window.reportedOcclusion = []
        postVisibility(window)
        await drainVisibilityUpdates()
        #expect(changes.last == false)
        window.reportedOcclusion = [.visible]
        postVisibility(window)
        await drainVisibilityUpdates()
        #expect(changes.last == true)
        view.isHidden = true
        await drainVisibilityUpdates()
        #expect(changes.last == false)
        view.isHidden = false
        await drainVisibilityUpdates()
        #expect(changes.last == true)

        window.reportedVisible = false
        postVisibility(window)
        await drainVisibilityUpdates()
        #expect(changes.last == false)
        window.reportedVisible = true
        postVisibility(window)
        // A queued visibility report must read the detached view's current state.
        window.contentView = nil
        await drainVisibilityUpdates()
        #expect(changes.last == false)
        let count = changes.count
        postVisibility(window)
        await drainVisibilityUpdates()
        #expect(changes.count == count)
    }

    private func postVisibility(_ window: NSWindow) {
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }

    private func drainVisibilityUpdates() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

private final class OrbVisibilityTestWindow: NSWindow {
    var reportedVisible = false
    var reportedOcclusion: NSWindow.OcclusionState = []
    override var isVisible: Bool { reportedVisible }
    override var occlusionState: NSWindow.OcclusionState { reportedOcclusion }
}
