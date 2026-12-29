import Testing
@testable import Typeflux

@Suite
struct TerminalRunnerWindowTests {
    @Test func screenTextTrimsTrailingBlanks() {
        #expect(TerminalRunnerTerminalView.trimmed("\n\na  \nb\n\n   \n") == "a\nb")
        #expect(TerminalRunnerTerminalView.trimmed("   ") == "")
    }
}
