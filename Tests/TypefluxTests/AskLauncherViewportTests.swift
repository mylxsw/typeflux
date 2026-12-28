import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Launcher viewport motion", .serialized, .exclusiveUIState)
@MainActor
struct AskLauncherViewportTests {
    @Test func `showing the same height does not publish`() {
        let viewport = AskLauncherViewport()
        var changes = 0
        let subscription = viewport.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        viewport.show(200)
        viewport.show(200)
        #expect(changes == 1, "only a new visible height re-renders the clip")
    }

    @Test func `a display clock in a window ticks until its callback stops`() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.orderFront(nil)
        let clock = AskDisplayClock()
        var times: [TimeInterval] = []
        clock.start(view: window.contentView) { time in
            times.append(time)
            return times.count < 3
        }
        #expect(clock.isRunning)
        for _ in 0 ..< 400 where clock.isRunning {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!clock.isRunning, "returning false ends the clock")
        #expect(times.count == 3)
        #expect(times == times.sorted(), "frames arrive in order")
    }

    @Test func `a callback that restarts the clock keeps the new run`() async throws {
        let clock = AskDisplayClock()
        var restarted = 0
        clock.start(view: nil) { _ in
            clock.start(view: nil) { _ in restarted += 1; return restarted < 2 }
            return false
        }
        for _ in 0 ..< 400 where clock.isRunning {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(restarted == 2, "the first run's end must not stop the run it started")
        clock.stop()
        #expect(!clock.isRunning)
    }

    @Test func `an animator that goes away stops its clock`() async throws {
        var animator: AskLauncherHeightAnimator? = AskLauncherHeightAnimator()
        var applied = 0
        animator?.update(from: 100, to: 500, animated: true, rate: 2) { _ in applied += 1 }
        try await Task.sleep(for: .milliseconds(40))
        animator = nil
        let count = applied
        try await Task.sleep(for: .milliseconds(80))
        #expect(applied == count, "no frames are applied for an animator that no longer exists")
    }

}

private final class ViewportActivationPolicy: ActivationPolicyControlling {
    var currentActivationPolicy: NSApplication.ActivationPolicy = .accessory
    func applyActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        currentActivationPolicy = policy
    }
}

@MainActor
private struct ViewportInputSource: AskLauncherInputSourceSelecting {
    func select(sourceID _: String) {}
}
