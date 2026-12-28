import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask responsive composer", .serialized, .exclusiveUIState)
@MainActor
struct AskComposerResponsiveTests {
    @Test func workspaceDensityReservesPrimaryControlsAndLauncherKeepsItsChrome() {
        for width: CGFloat in [320, 360, 440, 599, 600, 960] {
            for compact in [false, true] {
                let workspace = AskComposerLayout(launcher: false, compact: compact, width: width)
                #expect(workspace.condensedFooter == (width < 600))
                #expect(workspace.editorMaximumHeight == (compact ? 48 : 148))
                #expect(workspace.supplementalMaximumHeight == (compact ? 40 : 160))
                #expect(workspace.editorTopInset == (compact ? 6 : 14))
                #expect(workspace.editorBottomInset == (compact ? 2 : 4))
                #expect(workspace.footerHeight == (compact ? 40 : 48))
                let launcher = AskComposerLayout(launcher: true, compact: compact, width: width)
                #expect(!launcher.condensedFooter)
                #expect(launcher.editorMaximumHeight == 148)
                #expect(launcher.editorTopInset == AskComposerChrome.launcher.editorTopInset)
                #expect(launcher.editorBottomInset == AskComposerChrome.launcher.editorBottomInset)
                #expect(launcher.footerHeight == AskComposerChrome.launcher.footerHeight)
            }
        }
    }

    @Test func longestCompactDraftAndCommandPickerFitBelowTheNativeTitlebar() {
        let layout = AskComposerLayout(launcher: false, compact: true, width: 336)
        let composerHeight = layout.editorMaximumHeight + layout.editorTopInset + layout.editorBottomInset
            + layout.footerHeight + layout.supplementalMaximumHeight
        let paletteHeight: CGFloat = 68
        // The minimum supported window keeps 52 pt for its titlebar and 12 pt
        // for the composer's lower inset, even with all draft content present.
        #expect(composerHeight + paletteHeight + 8 + 52 + 12 <= 280)
    }

    @Test func commandPickerReservesACompleteRowAtIntermediateWindowHeights() {
        for height: CGFloat in [280, 320, 500, 560, 600, 700, 880] {
            let short = height < 500
            let available = height - 52 - (short ? 12 : 24)
            for supplements: CGFloat in [0, 40, 400] {
                let layout = AskComposerLayout(launcher: false, compact: short, width: 416,
                                               availableHeight: available, paletteOpen: true,
                                               supplementalHeight: supplements)
                let maximum = layout.paletteMaximumHeight(composerHeight: 0) ?? 0
                #expect(maximum >= 68)
                #expect(layout.maximumCardHeight + maximum + 8 <= available)
                #expect(layout.paletteMaximumHeight(composerHeight: layout.maximumCardHeight) == maximum)
                let closed = AskComposerLayout(launcher: false, compact: short, width: 416,
                                               availableHeight: available, supplementalHeight: supplements)
                #expect(closed.usesCompactMetrics == short)
            }
        }
        let launcher = AskComposerLayout(launcher: true, compact: false, width: 680,
                                          paletteOpen: true, supplementalHeight: 400)
        #expect(!launcher.usesCompactMetrics)
        #expect(launcher.paletteMaximumHeight(composerHeight: 400) == nil)
    }

    private func press(_ element: NSObject) throws {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        try #require(element.responds(to: selector), "The element can be pressed")
        _ = element.perform(selector)
    }

    @Test func queuedEditsSaveAndCancelWithoutLosingThePreviousText() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let call = AskToolCall(id: "responsive-edit", type: "function",
                               function: .init(name: "browser", arguments: #"{"action":"read"}"#))
        await fixture.api.setTool(call)
        fixture.model.setPermissionMode(.strict, launcher: false)
        fixture.model.draft.text = "Initial request"
        fixture.model.submitDraft()
        try await fixture.wait { !fixture.model.pendingApprovals.isEmpty }
        await fixture.api.setTool(nil)
        let conversation = try #require(fixture.model.selectedId)
        fixture.model.draft.text = "Queued request"
        fixture.model.submitDraft()
        let queued = try #require(fixture.model.queuedMessages.first)
        fixture.model.editQueued(queued.id)
        fixture.model.draft.text = "Updated request"
        #expect(fixture.model.isEditingQueued)
        fixture.model.saveQueuedEdit()
        #expect(!fixture.model.isEditingQueued)
        #expect(fixture.model.queuedMessages.first?.draft.text == "Updated request")
        fixture.model.editQueued(queued.id)
        fixture.model.draft.text = "Cancelled edit"
        fixture.model.cancelQueuedEdit()
        #expect(!fixture.model.isEditingQueued)
        #expect(fixture.model.queuedMessages.first?.draft.text == "Updated request")
        fixture.model.approve(conversationId: conversation, allowed: false)
        try await fixture.wait { fixture.model.busyIds.isEmpty }
    }
}

@MainActor
private final class EditorState: ObservableObject {
    @Published var text = String(repeating: "An editable long line of text\n", count: 30)
    @Published var maximumHeight: CGFloat = 148
    @Published var height: CGFloat = 32
}
