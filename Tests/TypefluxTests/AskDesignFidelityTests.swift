import AppKit
import SwiftUI
import Testing
@testable import Typeflux

/// The design-board details of the Liquid Glass workspace that are decided by
/// pure logic: geometry, labels, ordering and drawing helpers.
@Suite("Ask design fidelity", .exclusiveUIState)
struct AskDesignFidelityTests {
    // MARK: - Window and glass

    // MARK: - Transcript

    // MARK: - Composer, header and sidebar

    @Test func contextRingNeverShowsZeroForAStartedConversation() {
        #expect(AskContextUsageButton.percentText(nil) == "—")
        #expect(AskContextUsageButton.percentText(0) == "0%")
        #expect(AskContextUsageButton.percentText(0.0098) == "1%")
        #expect(AskContextUsageButton.percentText(0.426) == "43%")
        #expect(AskContextUsageButton.percentText(2) == "100%")
    }

    @Test func avatarInitials() {
        #expect(AskAvatar.initials("Demir Von") == "DV")
        #expect(AskAvatar.initials("mylxsw") == "MY")
        #expect(AskAvatar.initials("ana.li") == "AL")
        #expect(AskAvatar.initials("") == "")
    }

    @Test func composerShortcutsLiveInThePlaceholderAndHelp() {
        // The hint row under the composer is gone; its keys moved here.
        #expect(L("ask.input.placeholder").contains("/"))
        #expect(L("ask.followup.placeholder").contains("/"))
        #expect(L("ask.send.help").contains("↩"))
        #expect(L("ask.send.help").contains("⇧↩"))
        let rightOption = HotkeyBinding(keyCode: HotkeyBinding.rightOptionKeyCode, modifierFlags: 0)
        #expect(AskVoiceButton.help(shortcut: rightOption) != L("ask.voice.buttonHint"))
        #expect(L("ask.launcher.hint") != "ask.launcher.hint")
    }

    @Test func pinnedMemoryChipNamesItsApp() {
        let memory = AskMemory(global: "g", app: .init(id: "com.google.Chrome", name: "Chrome", excerpts: ["x"]))
        let items = AskContextChips.items(screenshot: .off, source: nil, sourceBundleID: nil, selection: nil,
                                          memory: nil, memoryPinned: true, pinnedMemory: memory)
        let chip = items.first { $0.kind == .memory }
        #expect(chip?.title == memory.chipTitle)
        #expect(chip?.badge == .app("com.google.Chrome"))
        let plain = AskContextChips.items(screenshot: .off, source: nil, sourceBundleID: nil, selection: nil,
                                          memory: nil, memoryPinned: true)
        #expect(plain.first { $0.kind == .memory }?.title == L("ask.memory"))
    }

    @Test func modelCapabilitiesReadAsWords() {
        let both = RegisteredModel(id: "m", name: "M", vision: true, reasoning: true)
        #expect(AskModelCapabilities.badges(both).map(\.text) == [L("ask.models.badge.vision")])
        #expect(AskModelCapabilities.badges(RegisteredModel(id: "t", name: "T")).isEmpty)
    }

    // MARK: - Tool cards and approval

    @Test func toolStepsShowTheirToolTagAndDetail() {
        let call = AskToolCall(id: "c", type: "function", function: .init(name: "browser", arguments: #"{"action":"read"}"#))
        #expect(AskToolStepRow.tag(call) == "browser.read")
        let bare = AskToolCall(id: "b", type: "function", function: .init(name: "web_search", arguments: "{}"))
        #expect(AskToolStepRow.tag(bare) == "web_search")
        let result = AskMessage(id: "r", role: "tool", text: "First line\nsecond", createdAt: Date())
        #expect(AskToolStepRow.detail(call, result: result) == "First line")
        #expect(AskToolStepRow.detail(call, result: nil) == nil)
        let file = AskToolCall(id: "f", type: "function",
                               function: .init(name: "files", arguments: #"{"action":"read","path":"/tmp/a.txt"}"#))
        #expect(AskToolStepRow.detail(file, result: result) == "/tmp/a.txt")
    }

    @Test func approvalHighlightsAllowingForTheConversationExceptForDestructiveSteps() {
        #expect(AskApprovalCard.primaryIsConversation(risk: .write, canAllowForConversation: true))
        #expect(!AskApprovalCard.primaryIsConversation(risk: .write, canAllowForConversation: false))
        #expect(!AskApprovalCard.primaryIsConversation(risk: .destructive, canAllowForConversation: true))
        #expect(AskApprovalCard.panelTint(.destructive) == StudioTheme.danger)
        #expect(AskApprovalCard.panelTint(.read) == AskTheme.accent)
    }

    // MARK: - Launcher

    @Test func slashPromptSuggestionsRemainAvailable() {
        #expect(AskSuggestion.all.map(\.key) == ["ask.suggest.screen", "ask.suggest.selection", "ask.suggest.page"])
        #expect(AskSuggestion.all.filter(\.screenshot).map(\.key) == ["ask.suggest.screen"])
        #expect(AskSuggestion.all.allSatisfy { $0.title != $0.key && $0.caption != $0.key + ".caption" })
        #expect(AskSuggestion.step(0, by: -1) == 2)
        #expect(AskSuggestion.step(2, by: 1) == 0)
        #expect(AskSuggestion.step(1, by: 1) == 2)
        #expect(AskSuggestion.step(0, by: 1, count: 0) == 0)
    }
}
