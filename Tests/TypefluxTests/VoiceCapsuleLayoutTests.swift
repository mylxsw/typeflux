import AppKit
import Testing
@testable import Typeflux

struct VoiceCapsuleLayoutTests {
    /// A 1512×982 laptop screen with a 37pt menu bar and a 200pt camera housing.
    private let notched = VoiceCapsuleScreenGeometry(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 875),
        hardwareNotch: VoiceCapsuleNotchGeometry(midX: 756, width: 200, height: 37, isHardware: true)
    )
    /// An external 2560×1440 display to the right, with a 25pt menu bar and no notch.
    private let external = VoiceCapsuleScreenGeometry(
        frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415)
    )

    private func preferences(
        _ style: VoiceCapsuleStyle,
        edge: VoiceCapsuleCornerEdge = .trailing,
        fallback: VoiceCapsuleNotchFallback = .simulateNotch
    ) -> VoiceCapsulePreferences {
        var preferences = VoiceCapsulePreferences()
        preferences.style = style
        preferences.cornerEdge = edge
        preferences.notchFallback = fallback
        return preferences
    }

    @Test func menuBarHeightIsTheGapAboveTheVisibleFrame() {
        #expect(notched.menuBarHeight == 37)
        #expect(external.menuBarHeight == 25)
        let fullScreen = VoiceCapsuleScreenGeometry(frame: external.frame, visibleFrame: external.frame)
        #expect(fullScreen.menuBarHeight == 0)
    }

    @Test func hardwareNotchSpansTheGapBetweenTheAuxiliaryAreas() throws {
        let notch = try #require(VoiceCapsuleLayout.hardwareNotch(
            frame: notched.frame, safeAreaTop: 37,
            topLeftArea: CGRect(x: 0, y: 945, width: 656, height: 37),
            topRightArea: CGRect(x: 856, y: 945, width: 656, height: 37)
        ))
        #expect(notch == VoiceCapsuleNotchGeometry(midX: 756, width: 200, height: 37, isHardware: true))
    }

    @Test func hardwareNotchRequiresATopInsetAndAGap() {
        let left = CGRect(x: 0, y: 945, width: 756, height: 37)
        let right = CGRect(x: 756, y: 945, width: 756, height: 37)
        #expect(VoiceCapsuleLayout.hardwareNotch(frame: notched.frame, safeAreaTop: 37, topLeftArea: left,
                                                 topRightArea: right) == nil)
        #expect(VoiceCapsuleLayout.hardwareNotch(frame: notched.frame, safeAreaTop: 0,
                                                 topLeftArea: CGRect(x: 0, y: 0, width: 600, height: 1),
                                                 topRightArea: CGRect(x: 900, y: 0, width: 600, height: 1)) == nil)
    }

    @Test func bottomAndCornerStylesIgnoreTheNotch() {
        #expect(VoiceCapsuleLayout.skin(for: preferences(.bottomCapsule), on: notched) == .bottomCapsule)
        #expect(VoiceCapsuleLayout.skin(for: preferences(.orbCapsule), on: notched) == .orbCapsule)
        #expect(VoiceCapsuleLayout.skin(for: preferences(.cornerCard, edge: .leading), on: notched) == .cornerCard(.leading))
        #expect(VoiceCapsuleLayout.skin(for: preferences(.cornerCard), on: external) == .cornerCard(.trailing))
    }

    @Test func notchIslandUsesTheHardwareNotchWhenPresent() {
        let skin = VoiceCapsuleLayout.skin(for: preferences(.notchIsland, fallback: .bottomCapsule), on: notched)
        #expect(skin == .notchIsland(VoiceCapsuleNotchGeometry(midX: 756, width: 200, height: 37, isHardware: true)))
    }

    @Test func notchIslandFallsBackOnDisplaysWithoutANotch() {
        let simulated = VoiceCapsuleLayout.skin(for: preferences(.notchIsland), on: external)
        #expect(simulated == .notchIsland(VoiceCapsuleNotchGeometry(
            midX: external.frame.midX, width: VoiceCapsuleLayout.simulatedNotchWidth, height: 25, isHardware: false
        )))
        #expect(VoiceCapsuleLayout.skin(for: preferences(.notchIsland, edge: .leading, fallback: .cornerCard),
                                        on: external) == .cornerCard(.leading))
        #expect(VoiceCapsuleLayout.skin(for: preferences(.notchIsland, fallback: .bottomCapsule), on: external)
            == .bottomCapsule)
    }

    @Test func screenChoice() {
        let frames = [notched.frame, external.frame]
        #expect(VoiceCapsuleLayout.screenIndex(for: .main, frames: frames, mouseLocation: .zero, activeIndex: 1) == 0)
        #expect(VoiceCapsuleLayout.screenIndex(for: .activeWindow, frames: frames, mouseLocation: .zero,
                                               activeIndex: 1) == 1)
        #expect(VoiceCapsuleLayout.screenIndex(for: .activeWindow, frames: frames, mouseLocation: .zero,
                                               activeIndex: nil) == 0)
        #expect(VoiceCapsuleLayout.screenIndex(for: .activeWindow, frames: frames, mouseLocation: .zero,
                                               activeIndex: 7) == 0)
        #expect(VoiceCapsuleLayout.screenIndex(for: .mouse, frames: frames, mouseLocation: CGPoint(x: 2000, y: 300),
                                               activeIndex: 0) == 1)
        // The top edge belongs to the screen (pointer on the menu bar).
        #expect(VoiceCapsuleLayout.screenIndex(for: .mouse, frames: frames, mouseLocation: CGPoint(x: 100, y: 982),
                                               activeIndex: 1) == 0)
        // Outside every screen: the active display, then the first.
        #expect(VoiceCapsuleLayout.screenIndex(for: .mouse, frames: frames, mouseLocation: CGPoint(x: -50, y: -50),
                                               activeIndex: 1) == 1)
        #expect(VoiceCapsuleLayout.screenIndex(for: .mouse, frames: frames, mouseLocation: CGPoint(x: -50, y: -50),
                                               activeIndex: nil) == 0)
        #expect(VoiceCapsuleLayout.screenIndex(for: .mouse, frames: [], mouseLocation: .zero, activeIndex: nil) == nil)
    }

    @Test func screenGeometryReadsARealScreen() throws {
        let screen = try #require(NSScreen.screens.first)
        let geometry = VoiceCapsuleScreenGeometry(screen: screen)
        #expect(geometry.frame == screen.frame)
        #expect(geometry.visibleFrame == screen.visibleFrame)
        #expect((geometry.hardwareNotch != nil) == (screen.safeAreaInsets.top > 0))
    }

}
