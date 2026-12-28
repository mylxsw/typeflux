import AppKit
import Foundation
import Testing
@testable import Typeflux

/// Workflow lists in the real launcher, driven by key presses: the arrows choose a
/// row, Return and ⌥↩ use it, ⇥ goes one level deeper and `variables` come back.
extension AskQuickResultsInteractionTests {
    /// Rows A (copied) and B (completes to "deeper"), then an invalid one; titles
    /// say what the script got, so a rerun shows.
    static let listScript = #"""
    print -r -- "{\"items\": [{\"uid\": \"a\", \"title\": \"A:$1:$TYPEFLUX_OPTION_SEEN\", \"arg\": \"alpha\", \"action\": \"copy\"},"
    print -r -- "{\"uid\": \"b\", \"title\": \"B\", \"arg\": \"beta\", \"autocomplete\": \"deeper\"},"
    print -r -- "{\"uid\": \"c\", \"title\": \"Sign in first\", \"valid\": false}], \"variables\": {\"seen\": \"yes\"}}"
    """#

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 1000 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), "timed out")
    }

    private func launcherDisplay(_ model: AskConversationModel) -> AskPluginDisplay? {
        guard let plugin = model.plugins.plugin else { return nil }
        return AskPluginDisplay(title: plugin.title, symbol: plugin.symbol, phase: model.plugins.phase)
    }
}
