import Foundation
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct AskSidePanelPresentationTests {


    @Test func previewDiagnosticsAreDeduplicated() {
        #expect(AskFilePreviewNotice.details("  resource failed\nresource failed\n\nOther error ") ==
                ["resource failed", "Other error"])
        #expect(AskFilePreviewNotice.details(" \n") == [])
    }

    // MARK: Files changed this round

    @Test func summariesNameHowAModifiedFileChanged() {
        #expect(AskWorkspaceFileChange(path: "a", kind: .added, writes: 1).summary == nil, "New files need no note")
        #expect(AskWorkspaceFileChange(path: "a", kind: .modified).summary == nil)
        #expect(AskWorkspaceFileChange(path: "a", kind: .modified, writes: 1, edits: 2).summary
            == L("ask.fileChanges.rewritten"))
        #expect(AskWorkspaceFileChange(path: "a", kind: .modified, edits: 2).summary == L("ask.fileChanges.edited", 2))
        #expect(AskFileChangesView.countText(added: 2, modified: 1)
            == L("ask.fileChanges.added", 2) + " · " + L("ask.fileChanges.modified", 1))
        #expect(AskFileChangesView.countText(added: 0, modified: 3) == L("ask.fileChanges.modified", 3))
        #expect(AskFileChangesView.countText(added: 0, modified: 0).isEmpty)
        let ref = AskArtifactRef(id: "abcdef1234", ownerId: "o", conversationId: "c", runId: "r", version: "v",
                                 mediaType: "text/html", sizeBytes: 1, sha256: "s", cleanup: "none")
        #expect(AskArtifactTab.defaultName(ref) == L("ask.sidePanel.artifact") + " abcdef12.html")
        var zip = ref
        zip.mediaType = "application/vnd.api+json"
        #expect(AskArtifactTab.defaultName(zip) == L("ask.sidePanel.artifact") + " abcdef12")
    }
}
