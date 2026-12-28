import Foundation
import Testing
@testable import Typeflux

@Suite("Ask quick result replacement")
struct AskQuickResultsScrollTests {
    private func results(_ prefix: String, count: Int) -> AskQuickResults {
        let matches = (0 ..< count).map { index in
            AskAppMatch(entry: AskAppEntry(name: "\(prefix) \(index)",
                                          url: URL(fileURLWithPath: "/Applications/\(prefix)\(index).app"),
                                          bundleID: "test.\(prefix).\(index)", names: []), score: 0.9)
        }
        return AskQuickResults(apps: matches, lead: true)
    }

    @Test func aReplacementBatchOwnsItsHighlight() {
        var expanded = results("expanded", count: 12)
        expanded.highlight(11)
        #expect(expanded.highlightedRow == .app(11))

        var replaced = results("replaced", count: 12)
        replaced.highlight(11)
        #expect(replaced.highlightedRow == .app(11))
        #expect(results("short", count: 1).highlightedRow != .app(11))
        #expect(AskQuickResults(apps: [], lead: false).highlightedRow == .askAI)
    }
}
