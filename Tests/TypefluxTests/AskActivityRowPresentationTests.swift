import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Quiet activity rows", .exclusiveUIState)
@MainActor struct AskActivityRowPresentationTests {
    private func call(_ name: String, _ arguments: String, id: String = "call") -> AskToolCall {
        .init(id: id, function: .init(name: name, arguments: arguments))
    }

    @Test func reasoningPreviewUsesContentWithoutLabelsOrLineBreaks() {
        #expect(AskReasoningText.preview("  先检查文件。\n\n再验证修改。\t继续。 ") == "先检查文件。 再验证修改。 继续。")
        #expect(AskReasoningText.preview("") == "")
        #expect(AskReasoningText.preview(" \n\t") == "")
        #expect(AskReasoningText.preview(String(repeating: "长", count: 10000)).count == 600)
        #expect(AskReasoningText.preview("**Inspect** the `file`.") == "**Inspect** the `file`.")
    }

    @Test func commandsShowTheirActualCommandAndFilesShowTheirPathOnce() {
        let command = call("run_command", #"{"command":"pwd; rg --files","timeout":30}"#)
        #expect(AskActivityRowPresentation.command(command) == "pwd; rg --files")
        let batch = AskActivityGroup(id: "batch", messages: [
            .init(id: "batch", role: "assistant", text: "", toolCalls: [command, command], createdAt: .distantPast)
        ])
        #expect(AskActivityRowPresentation.groupTitle(batch) == L("ask.activity.commands", 2))
        #expect(AskActivityRowPresentation.title(command).hasSuffix("pwd; rg --files"))
        let read = call("files", #"{"action":"read","path":"work/site/style.css"}"#)
        let title = AskActivityRowPresentation.title(read)
        #expect(title.components(separatedBy: "style.css").count == 2)
        #expect(title.hasSuffix("work/site/style.css"))
        #expect(AskActivityRowPresentation.command(read) == nil)
        #expect(AskActivityRowPresentation.command(call("run_command", "invalid")) == nil)
        #expect(AskActivityRowPresentation.command(call("command_job", #"{"action":"status"}"#)) == nil)
        #expect(AskActivityRowPresentation.command(call("command_job", #"{"action":"start","command":"make test"}"#)) == "make test")
        #expect(AskActivityRowPresentation.title(call("files", #"{"action":"search","query":"TODO","path":"work/"}"#)).contains("TODO work/"))
        #expect(!AskActivityRowPresentation.title(call("browser", "{}")).isEmpty)
        let long = String(repeating: "x", count: 10000)
        #expect(AskActivityRowPresentation.title(call("run_command", "{\"command\":\"\(long)\"}")).count < 400)
    }

    @Test func narrationSplitsToolGroupsWithoutLosingReasoningOrStableOutputOwnership() throws {
        let now = Date()
        let first = AskMessage(id: "a", role: "assistant", text: "I will inspect the files.",
                               toolCalls: [call("files", #"{"action":"read","path":"work/a"}"#)], createdAt: now,
                               reasoning: "Private process detail", runId: "run")
        let next = AskMessage(id: "b", role: "assistant", text: "Found the issue.",
                              toolCalls: [call("run_command", #"{"command":"make test"}"#, id: "test")], createdAt: now)
        let changes = ["a": [AskWorkspaceFileChange(path: "work/a", kind: .modified)]]
        let rows = AskActivity.items([first, next], results: [], fileChanges: changes)
        #expect(rows.map(\.id) == ["a/progress", "a", "b/progress", "b", "outcome-run"])
        #expect(rows[0].isProgress)
        guard case let .message(note) = rows[0].kind, case let .activity(group) = rows[1].kind else {
            Issue.record("Expected narration followed by a tool group"); return
        }
        #expect(note.id == first.id, "References must use the persisted message ID, not the visual row ID")
        #expect(note.text == first.text && note.reasoning == nil && note.toolCalls == nil)
        #expect(group.messages[0].text.isEmpty)
        #expect(group.messages[0].reasoning == first.reasoning)
        #expect(group.calls == first.toolCalls)
        #expect(AskActivityRowPresentation.groupTitle(group) == AskActivity.Category.files.title)
        #expect(!AskActivityRowPresentation.groupTitle(.init(id: "empty", messages: [])).isEmpty)
        let repeated = AskActivityGroup(id: "mixed", messages: [first, first, next])
        #expect(AskActivityRowPresentation.groupTitle(repeated) == AskActivity.Category.files.title + " · " + AskActivity.Category.code.title)
    }

}
