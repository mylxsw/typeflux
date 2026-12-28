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

}
