import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// GUL-464: what a new conversation fixes before its first message sits on the new
/// page (the chat/work switch and the storage menu under the composer); the
/// composer keeps only what can change mid-conversation.
@Suite("Ask new conversation page", .serialized, .exclusiveUIState)
@MainActor
struct AskNewConversationBarTests {
    // MARK: - Pure rules

    @Test func storageFollowsTemporarySignInAndChoice() {
        #expect(AskNewConversationBar.storage(temporary: true, signedIn: true, local: true) == .temporary)
        #expect(AskNewConversationBar.storage(temporary: true, signedIn: false, local: false) == .temporary)
        #expect(AskNewConversationBar.storage(temporary: false, signedIn: false, local: false) == .localOnly)
        #expect(AskNewConversationBar.storage(temporary: false, signedIn: true, local: true) == .choice(.local))
        #expect(AskNewConversationBar.storage(temporary: false, signedIn: true, local: false) == .choice(.cloud))
    }

}
