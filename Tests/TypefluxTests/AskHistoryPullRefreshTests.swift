import AppKit
import Testing
@testable import Typeflux

@Suite("Ask native pull refresh", .exclusiveUIState)
@MainActor
struct AskHistoryPullRefreshTests {
    private func pull(_ probe: AskHistoryPullRefresh.Probe, momentum: NSEvent.Phase = [], atTop: Bool = true,
                      phases: [NSEvent.Phase]) {
        for phase in phases { probe.observeWheel(phase: phase, momentum: momentum, atTop: atTop) }
    }
}
