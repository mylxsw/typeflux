import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask reasoning viewport", .serialized, .exclusiveUIState)
@MainActor struct AskReasoningTextTests {

    private final class ScrollReceiver: NSResponder {
        var received = false
        override func scrollWheel(with _: NSEvent) { received = true }
    }
}
