import AppKit
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct AskWorkflowNoticeTests {

    @Test func `an explicit HUD after copy overrides the default confirmation`() async throws {
        try await AskQuickResultsInteractionTests().withPasteboard { pasteboard in
            let fixture = try AskTestFixture()
            defer { fixture.model.resetSession() }
            var events: [String] = []
            fixture.model.passiveNotice = { events.append($0) }
            let host = AskWorkflowLauncherActionHost(model: fixture.model) { events.append("dismiss") }
            host.copy("result")
            host.hud("Custom confirmation")
            #expect(events.isEmpty)
            host.close()
            host.close()
            #expect(events == ["dismiss", "Custom confirmation"])
            #expect(pasteboard.string(forType: .string) == "result")
            host.copy("after close")
            #expect(events.last == L("workflow.result.copied"))
        }
    }

    private func waitUntilHidden(_ notice: AskWorkflowNoticePanel, attempts: Int = 150) async throws {
        for _ in 0 ..< attempts where notice.isVisible {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!notice.isVisible)
    }
}
