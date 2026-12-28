import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct RingSettingsViewTests {

    private var sample: [RingAction] {
        RingConfiguration.defaultActions()
    }

    private var library: RingActionLibrary {
        RingActionLibrary(keywords: [KeywordHotkeyOption(keyword: AskKeyword(keyword: "fy", pluginID: "translate"),
                                                         name: "Translate")],
                          apps: [RingLibraryApp(name: "Finder", bundleIdentifier: "com.apple.finder")],
                          shortcuts: ["Pomodoro"])
    }

    @Test
    func `preview maps points to slices clockwise from the top`() {
        let geometry = RingPreviewGeometry(size: 300, count: 4)
        #expect(geometry.index(at: geometry.center) == nil)
        #expect(geometry.index(at: CGPoint(x: 150, y: 150 - geometry.outerRadius + 4)) == 0)
        #expect(geometry.index(at: CGPoint(x: 150 + geometry.outerRadius - 4, y: 150)) == 1)
        #expect(geometry.index(at: CGPoint(x: 150, y: 150 + geometry.outerRadius - 4)) == 2)
        #expect(geometry.index(at: CGPoint(x: 150 - geometry.outerRadius + 4, y: 150)) == 3)
        #expect(geometry.index(at: CGPoint(x: 0, y: 0)) == nil)
        #expect(RingPreviewGeometry(size: 300, count: 0).index(at: CGPoint(x: 150, y: 80)) == nil)
        let point = geometry.point(at: 10, angle: geometry.angle(of: 0))
        #expect(abs(point.x - 150) < 0.001 && abs(point.y - 140) < 0.001)
    }
}

/// Per-app scopes.
