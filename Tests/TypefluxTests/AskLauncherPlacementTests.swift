import AppKit
import Testing
@testable import Typeflux

@Suite("Ask launcher placement", .exclusiveUIState)
struct AskLauncherPlacementTests {
    private let screen = NSRect(x: 0, y: 40, width: 1512, height: 900)

    @Test func launcherRestoresAnAnchorAndClampsOutOfBoundsPositions() {
        let display = NSRect(x: 200, y: -100, width: 2400, height: 1600)
        let anchor = AskLauncherPlacement.Anchor(left: 100, fromTop: 80)
        let frame = AskLauncherPlacement.preferredFrame(on: display, anchor: anchor)
        #expect(AskLauncherPlacement.anchor(of: frame, on: display) == anchor)
        #expect(frame.size == NSSize(width: AskMetrics.launcherWidth, height: AskLauncherPlacement.restingHeight))
        let outside = AskLauncherPlacement.preferredFrame(on: display, anchor: .init(left: 3000, fromTop: -100))
        #expect(outside.maxX == display.maxX - AskLauncherPlacement.screenMargin)
        #expect(outside.maxY == display.maxY - AskLauncherPlacement.screenMargin)
    }

    @Test func aRememberedAnchorOpensWhereItWasLeft() {
        let anchor = AskLauncherPlacement.Anchor(left: 100, fromTop: 80)
        let frame = AskLauncherPlacement.frame(height: 114, width: 680, screen: screen, anchor: anchor)
        #expect(frame.minX == screen.minX + 100)
        #expect(frame.maxY == screen.maxY - 80)
        #expect(AskLauncherPlacement.top(on: screen, anchor: anchor) == frame.maxY)
        #expect(AskLauncherPlacement.anchor(of: frame, on: screen) == anchor)
    }

    @Test func anchorsAreMeasuredFromTheScreensOwnCorner() {
        // A second display to the left of and below the main one.
        let external = NSRect(x: -1920, y: -200, width: 1920, height: 1050)
        let frame = NSRect(x: -1500, y: 400, width: 680, height: 114)
        let anchor = AskLauncherPlacement.anchor(of: frame, on: external)
        #expect(anchor == AskLauncherPlacement.Anchor(left: 420, fromTop: 336))
        #expect(AskLauncherPlacement.frame(height: 114, width: 680, screen: external, anchor: anchor) == frame)
    }

    @Test func draggingNearTheCentreLineSnapsOntoIt() {
        let centred = (screen.midX - 340).rounded()
        let near = AskLauncherPlacement.snapped(origin: NSPoint(x: centred + 7, y: 420), width: 680, screen: screen)
        #expect(near == NSPoint(x: centred, y: 420))
        let below = AskLauncherPlacement.snapped(origin: NSPoint(x: centred - 8, y: 10), width: 680, screen: screen)
        #expect(below.x == centred)
        let away = NSPoint(x: centred + 9, y: 420)
        #expect(AskLauncherPlacement.snapped(origin: away, width: 680, screen: screen) == away)
    }

    @Test @MainActor func everyDisplayHasAStableKey() throws {
        _ = NSApplication.shared
        let display = try #require(NSScreen.main ?? NSScreen.screens.first)
        let key = AskLauncherPlacement.key(for: display)
        #expect(!key.isEmpty)
        #expect(AskLauncherPlacement.key(for: display) == key)
    }
}
