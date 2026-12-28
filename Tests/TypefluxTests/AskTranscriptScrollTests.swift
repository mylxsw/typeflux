import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Transcript user scrolling", .exclusiveUIState)
@MainActor
struct AskTranscriptScrollTests {

    @Test func bottomToleranceIncludesFooterButNotHistory() {
        for distance: CGFloat in [-30, 0, 8, 12] {
            #expect(AskTranscriptScrollObserver.ObserverView.isAtBottom(distance: distance))
        }
        #expect(!AskTranscriptScrollObserver.ObserverView.isAtBottom(distance: 13))
        #expect(!AskTranscriptScrollObserver.ObserverView.isAtBottom(distance: 200))
    }

}
