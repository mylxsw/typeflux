import AppKit
import Foundation
import Testing
@testable import Typeflux

/// Script actions, images and `runKeyword` in the real launcher, driven by its keys.
/// They swap the copy pasteboard like the other launcher tests, so they live in this
/// serialized suite.
extension AskQuickResultsInteractionTests {

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 600 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), "timed out")
    }

    @Test func `a question left open is answered no`() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let model = fixture.model
        let asked = Task { @MainActor in
            await model.requestWorkflowApproval(AskWorkflowApproval(workflowName: "A", host: "a.com"))
        }
        try await fixture.wait { model.workflowApproval != nil }
        model.finishPluginResult()
        #expect(await asked.value == false && model.workflowApproval == nil)
        let again = Task { @MainActor in
            await model.requestWorkflowApproval(AskWorkflowApproval(workflowName: "A", host: "b.com"))
        }
        try await fixture.wait { model.workflowApproval?.host == "b.com" }
        let newer = Task { @MainActor in
            await model.requestWorkflowApproval(AskWorkflowApproval(workflowName: "A", host: "c.com"))
        }
        try await fixture.wait { model.workflowApproval?.host == "c.com" }
        #expect(await again.value == false, "a newer question answers the older one no")
        model.answerWorkflowApproval(true)
        #expect(await newer.value == true)
        model.answerWorkflowApproval(true)
        // A closed launcher, or one handed to another keyword, cannot ask.
        let closed = AskWorkflowLauncherActionHost(model: model, workflowID: "w") {}
        closed.close()
        #expect(await closed.approve(host: "d.com") == false && model.workflowApproval == nil)
        #expect(await (AskWorkflowLauncherActionHost(model: model) {}).approve(host: "d.com") == false,
                "no workflow to remember it for")
    }
}
