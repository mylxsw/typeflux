import Testing
@testable import Typeflux

@Suite("Launcher permission selection", .serialized, .exclusiveUIState)
@MainActor
struct AskLauncherPaletteRenderTests {
    @Test func `the permission mode stays selected while keyboard highlight moves`() {
        let rows = AskCommandCatalog.submenu(.permissionMode, context: AskCommandContext(permissionMode: .yolo))
            .map { AskCommandMatcher.Match(command: $0, score: 1, highlights: []) }
        #expect(rows.map(\.command.selected) == [false, false, true])
        var state = AskCommandPaletteState()
        // The highlight rests on strict, which is not the current mode.
        state.update(rows: rows, query: "")
        #expect(state.highlighted == 0)
    }
}
