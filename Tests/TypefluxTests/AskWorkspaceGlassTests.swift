import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask workspace glass")
struct AskWorkspaceGlassTests {
    @Test(arguments: [AskGlassMaterial.liquidGlass, .visualEffect, .opaque])
    func accessibilitySettingsOverrideEvenPinnedGlass(material: AskGlassMaterial) {
        #expect(AskGlassBackground.effectiveMaterial(material, reduceTransparency: true,
                                                   increasedContrast: false) == .opaque)
        #expect(AskGlassBackground.effectiveMaterial(material, reduceTransparency: false,
                                                   increasedContrast: true) == .opaque)
        #expect(AskGlassBackground.effectiveMaterial(material, reduceTransparency: false,
                                                   increasedContrast: false) == material)
    }

    @Test func transcriptFollowsTheEndOnlyWhenItIsAboveTheComposer() {
        // 600pt viewport, composer and banners cover the bottom 120pt.
        #expect(AskPresentation.isFollowingBottom(markerTop: 480, viewport: 600, coveredBottom: 120))
        #expect(AskPresentation.isFollowingBottom(markerTop: 500, viewport: 600, coveredBottom: 120))
        #expect(!AskPresentation.isFollowingBottom(markerTop: 520, viewport: 600, coveredBottom: 120))
        // Hidden under the composer is not "at the end", although it is inside the viewport.
        #expect(!AskPresentation.isFollowingBottom(markerTop: 590, viewport: 600, coveredBottom: 120))
    }

    @Test func followingBottomWithoutChromeKeepsThePreviousTolerance() {
        #expect(AskPresentation.isFollowingBottom(markerTop: 624, viewport: 600, coveredBottom: 0))
        #expect(!AskPresentation.isFollowingBottom(markerTop: 625, viewport: 600, coveredBottom: 0))
        // A not-yet-measured (negative) height never widens the window.
        #expect(!AskPresentation.isFollowingBottom(markerTop: 625, viewport: 600, coveredBottom: -50))
    }

    @Test func titleBarButtonHelpCarriesItsShortcut() {
        #expect(AskTitleBarButton.help(label: "新对话", shortcut: "⌘N") == "新对话 ⌘N")
        #expect(AskTitleBarButton.help(label: "搜索对话", shortcut: nil) == "搜索对话")
    }
}
