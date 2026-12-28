import AppKit
import Foundation
import Testing
@testable import Typeflux

/// Esc layers, Return on the highlighted row, "Ask AI" only with something to
/// ask, and the results area settling to its rows, in the real launcher.
extension AskQuickResultsInteractionTests {
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition(), "timed out")
    }
}
