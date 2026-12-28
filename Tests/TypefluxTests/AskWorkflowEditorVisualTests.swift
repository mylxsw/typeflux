import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask workflow editor behavior", .serialized, .exclusiveUIState)
@MainActor
struct AskWorkflowEditorVisualTests {
    private static let script = """
    #!/bin/zsh
    # fx: convert an amount between currencies, e.g. "fx 100 usd jpy".
    amount=${1%% *}
    print -r -- "$amount USD = 14,912.30 JPY"
    print -r -- "1 USD = 149.123 JPY"

    """

    private let manifest: [String: Any] = [
        "schema": 1, "id": "local.fx", "name": "汇率换算", "description": "实时汇率换算",
        "keywords": [
            ["keyword": "fx", "title": "汇率"],
            ["keyword": "rate", "title": "汇率表", "options": ["to": "usd,eur,jpy"]]
        ],
        "input": ["argument": "optional", "selection": "ifEmpty"], "run": ["mode": "onSubmit", "timeoutSeconds": 10],
        "command": ["runtime": "zsh", "script": "main.sh", "args": ["{query}"]], "output": "text"
    ]

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0 ..< 1500 where !condition() {
            try? await Task.sleep(for: .milliseconds(4))
        }
    }

    private func editor(_ fixture: AskWorkflowFixture,
                        api: any AskAPI = AskWorkflowScriptedAPI([]),
                        askBeforeTesting: Bool = false) throws -> AskWorkflowEditorModel {
        try fixture.write(
            "local.fx",
            manifest: manifest,
            files: ["main.sh": Self.script, "README.md": "# fx\n"],
            executable: ["main.sh"]
        )
        try fixture.write(
            "md",
            manifest: AskWorkflowFixture.inline(
                "md",
                keyword: "md",
                script: "pandoc -t html",
                extra: ["name": "Markdown 转 HTML"]
            )
        )
        try fixture.write("broken", manifest: ["id": "broken", "name": "打开项目", "keywords": [["keyword": "code"]],
                                               "command": ["runtime": "typescript", "script": "main.ts"]])
        fixture.store.reload()
        fixture.store.trust("local.fx")
        fixture.store.trust("md")
        let defaults = UserDefaults(suiteName: "wf-visual-\(UUID().uuidString)")!
        let library = AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false)
        for entry in AskToolAuthorization.builtins where AskWorkflowAuthorTools.names.contains(entry.tool) {
            let permission: AskToolPermission = askBeforeTesting && entry.tool == AskWorkflowAuthorTools.test ? .ask : .allow
            library.settings.setToolPermission(permission, entry: entry, mode: .standard)
        }
        let assistant = AskWorkflowAssistant(dependencies: .init(
            api: api, session: { ("owner", "token") }, deviceId: "device",
            modelLibrary: library, defaults: defaults
        ))
        let model = AskWorkflowEditorModel(store: fixture.store, settings: fixture.settings, assistant: assistant,
                                           tester: AskWorkflowTester(home: fixture.home.path))
        model.staging = AskWorkflowStaging(root: fixture.home.appendingPathComponent("drafts"))
        model.watchInterval = 0
        model.open("local.fx")
        return model
    }

    @Test func assistantProposalAndApproval() async throws {
        var proposed = manifest
        proposed["keywords"] = [["keyword": "fx", "title": "汇率"], ["keyword": "rate", "title": "汇率表"]]
        let api = AskWorkflowScriptedAPI([
            .tool("workflow_read", [:]),
            .tool("workflow_check_keyword", ["keyword": "rate"]),
            .tool("workflow_propose", ["summary": "加了关键字 rate，并把汇率保留两位小数。", "manifest": proposed,
                                       "files": [["path": "main.sh", "content": Self.script]]]),
            .tool("workflow_test", ["inputs": [["query": "100 usd jpy"]]]),
            .tool("workflow_propose", ["summary": "查不到时改查备用服务。", "manifest": proposed,
                                       "files": [[
                                           "path": "main.sh",
                                           "content": Self.script + "curl -s https://rates.example.invalid/latest/USD\n"
                                       ]]]),
            .reply("Review the revised proposal before running it.")
        ])
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture, api: api)
        model.assistant.send("再加一个 rate 关键字，汇率保留两位小数")
        await waitFor { !model.assistant.isBusy }
        try #require(model.proposals.count == 2)
        let test = Task { await model.testLatestProposal([.init(query: "100 usd jpy")]) }
        defer { test.cancel(); model.close() }
        await waitFor { model.pendingRun != nil }
        try #require(model.pendingRun != nil)
        model.previewingProposal = model.latestProposal?.id
        try #require(model.fallbackProposal.map { model.proposalNumber($0.id) } == 1)
        model.useFallbackProposal()
        #expect(await test.value == nil)
        #expect(!model.assistant.isBusy && model.draft?.manifest?.keywords.count == 2)
    }

    @Test func failingTestRunPointsAtTheLine() async throws {
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture)
        model.setText(
            Self.script.replacingOccurrences(
                of: "amount=${1%% *}",
                with: "amount=${1%% *}\nlookup_rate \"$1\" || exit 1"
            ),
            of: "main.sh"
        )
        _ = model.save()
        model.testQuery = "100 usd xyz"
        model.runTest()
        await waitFor { !model.isTesting && !model.results.isEmpty }
        #expect(model.failureLocation?.line == 4)
    }

    @Test func generationShowsItsProgressInTheSheet() async throws {
        var manifest = manifest
        manifest["id"] = "local.wc"
        manifest["name"] = "单词计数"
        manifest["keywords"] = [["keyword": "wc"]]
        let api = AskWorkflowScriptedAPI([
            .tool("workflow_environment", ["commands": ["wc"]]),
            .tool("workflow_propose", ["summary": "统计字数", "manifest": manifest,
                                       "files": [[
                                           "path": "main.sh",
                                           "content": "#!/bin/zsh\nprint -r -- \"${#1} chars\"\n"
                                       ]]]),
            .tool("workflow_test", ["inputs": [["query": "hello"], ["query": ""]]]),
            .reply("好了：输入 wc 加文字就能统计字数。")
        ])
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture, api: api)
        #expect(model.generate(description: "输入 wc 加一段文字时，统计字数", name: "", keyword: "wc", id: "local.wc",
                               runtime: .zsh))
        await waitFor { !model.assistant.isBusy }
    }

    @Test func generationAsksBeforeRunningRiskyCodeAndShowsErrors() async throws {
        var manifest = manifest
        manifest["id"] = "local.workflow"
        manifest["keywords"] = [["keyword": "endpoint"]]
        let api = AskWorkflowScriptedAPI([
            .tool("workflow_propose", ["summary": "检查服务", "manifest": manifest,
                                       "files": [["path": "main.sh", "content": "#!/bin/zsh\ncurl --head https://endpoint.example.invalid\n"]]]),
            .tool("workflow_test", ["inputs": [["query": "x"]]]),
            .reply("好了。")
        ])
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture, api: api, askBeforeTesting: true)
        #expect(model.generate(description: "检查服务", name: "", keyword: "", id: "local.workflow",
                               runtime: nil))
        await waitFor { model.assistant.pendingPermission?.function.name == AskWorkflowAuthorTools.test }
        try #require(model.assistant.pendingPermission?.function.name == AskWorkflowAuthorTools.test)
        model.assistant.resolveToolPermission(false)
        await waitFor { !model.assistant.isBusy }
    }

    @Test func bannersAndEmptyStates() async throws {
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture)
        let size = NSSize(width: 1220, height: 720)
        model.message = "没保存：磁盘已满"
        _ = model.submit(AskWorkflowProposal(summary: "", manifestText: nil,
                                             files: ["main.sh": Self.script + "# more\n"], deletes: []))
        try model.apply(#require(model.latestProposal?.id))
        #expect(model.canUndoProposal)
        model.undoProposal()
        model.message = nil
        try fixture.write(
            "local.new",
            manifest: AskWorkflowFixture.inline("local.new", keyword: "nw", script: "print hi")
        )
        fixture.store.reload()
        model.open("local.new")
        #expect(model.needsTrust)
        model.close()
    }

}

@Suite("Ask workflow editor window and code view", .exclusiveUIState)
@MainActor
struct AskWorkflowEditorWindowTests {
    @Test func theWindowOpensWorkflowsAndAsksBeforeDroppingEdits() throws {
        _ = NSApplication.shared
        let fixture = try AskWorkflowFixture()
        try fixture.write("local.w", manifest: AskWorkflowFixture.inline("local.w", keyword: "ww", script: "print hi"))
        fixture.store.reload()
        fixture.store.trust("local.w")
        let defaults = try #require(UserDefaults(suiteName: "wf-window-\(UUID().uuidString)"))
        let controller = AskWorkflowEditorWindowController(store: fixture.store, settings: fixture.settings)
        controller.assistantDependencies = {
            .init(api: AskWorkflowScriptedAPI([]), session: { ("owner", "token") }, deviceId: "device",
                  modelLibrary: AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false),
                  defaults: defaults)
        }
        controller.show()
        let model = try #require(controller.model)
        let window = try #require(controller.window)
        defer { window.orderOut(nil) }
        #expect(model.workflowID == "local.w" && window.isVisible)
        controller.show(workflowID: "local.w", path: "workflow.json", line: 2)
        #expect(model.reveal?.line == 2)
        model.set("Renamed", at: ["name"])
        var answers: [NSApplication.ModalResponse] = [.cancel, .alertSecondButtonReturn, .alertFirstButtonReturn]
        controller.confirmClose = { answers.removeFirst() }
        #expect(!controller.windowShouldClose(window), "cancel keeps the window")
        #expect(controller.windowShouldClose(window), "don't save closes")
        #expect(controller.windowShouldClose(window) && !model.isDirty, "save closes after saving")
        #expect(fixture.store.workflow("local.w")?.manifest?.name == "Renamed")
        controller.fix(workflowID: "local.w", query: "q", error: "boom")
        #expect(model.testQuery == "q")
        #expect(model.assistant.items.first
            .map {
                if case let .user(_, text) = $0 {
                    text.contains("boom")
                } else {
                    false
                }
            } == true)
        controller.showNew(.template)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        #expect(controller.window == nil && model.draft == nil)
        controller.show(workflowID: "local.w")
        #expect(controller.window != nil && model.workflowID == "local.w")
        controller.window?.orderOut(nil)
    }

    @Test func theCodeViewKeepsIndentationAndTabsAsSpaces() {
        var text = "def run():\n    x = 1"
        let view = AskWorkflowCodeView(
            text: Binding(get: { text }, set: { text = $0 }),
            language: .python,
            markers: [2: "bad"]
        )
        let coordinator = view.makeCoordinator()
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        textView.isRichText = false
        coordinator.textView = textView
        textView.string = text
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        #expect(coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(textView.string == "def run():\n    x = 1\n    ")
        #expect(coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertTab(_:))))
        #expect(textView.string.hasSuffix("\n        "))
        #expect(!coordinator.textView(textView, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
        coordinator.textDidChange(Notification(name: NSText.didChangeNotification))
        #expect(text == textView.string)
        #expect(AskWorkflowCodeView.Coordinator.indentWidth("a\n  b\n    c") == 2)
        #expect(AskWorkflowCodeView.Coordinator.indentWidth("a\n    b") == 4)
        #expect(AskWorkflowCodeView.Coordinator.indentWidth("a") == 4)
        coordinator.highlight(all: true)
        coordinator.reveal(line: 2)
        #expect(textView.selectedRange().location == 11)
        for token in [AskWorkflowSyntaxHighlighter.Token.comment, .string, .keyword, .number, .call, .key] {
            _ = token.color
        }
    }

}

extension AskWorkflowEditorVisualTests {
    @Test(arguments: ["", "short", "你好"])
    func replacingCodeWithShorterTextKeepsAValidSelection(replacement: String) async throws {
        _ = NSApplication.shared
        let original = "A longer source file"
        let hosting = NSHostingView(rootView: AskWorkflowCodeView(text: .constant(original), language: .plain))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        func findTextView(_ view: NSView) -> NSTextView? {
            (view as? AskWorkflowTextView) ?? view.subviews.lazy.compactMap(findTextView).first
        }
        let textView = try #require(findTextView(hosting))
        textView.setSelectedRange(NSRange(location: (original as NSString).length, length: 0))
        hosting.rootView = AskWorkflowCodeView(text: .constant(replacement), language: .plain)
        try await Task.sleep(for: .milliseconds(200))
        #expect(textView.string == replacement)
        #expect(textView.selectedRanges.count == 1)
        #expect(textView.selectedRange() == NSRange(location: (replacement as NSString).length, length: 0))
    }

    @Test(arguments: [false, true])
    func anOpenGenerationSheetUpdatesWhenOnlyTheAssistantFinishes(failed: Bool) async throws {
        let api = AskWorkflowScriptedAPI([.running, failed ? .fail("Generation failed") : .reply("Ready to review")],
                                         holdRunning: true)
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture, api: api)
        #expect(model.generate(description: "Count words", name: "", keyword: "wc", id: "local.wc", runtime: .zsh))
        _ = model.submit(AskWorkflowProposal(summary: "Words", manifestText: nil,
                                             files: ["main.sh": "print hello"], deletes: []))
        let accessibility = AskWorkspaceTestAccessibility()
        defer { accessibility.restore(); model.close() }
        let window = generationWindow(model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(sheetElement("ask.workflow.editor.new.stop", in: window) != nil)
        #expect(sheetElement("ask.workflow.editor.new.review", in: window) == nil)
        await api.releaseRunning()
        await waitFor { !model.assistant.isBusy }
        try await Task.sleep(for: .milliseconds(200))
        #expect(sheetElement("ask.workflow.editor.new.stop", in: window) == nil)
        #expect(sheetEnabled("ask.workflow.editor.new.save", in: window) == true)
        #expect(sheetEnabled("ask.workflow.editor.new.review", in: window) == true)
        #expect(sheetText(in: window).contains(failed ? "Generation failed" : "Ready to review"))
    }

    @Test(arguments: [false, true])
    func stopInAnOpenSheetRefreshesControlsAndKeepsTheProposal(hasProposal: Bool) async throws {
        let api = AskWorkflowScriptedAPI([.running], holdRunning: true)
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture, api: api)
        #expect(model.generate(description: "Count words", name: "", keyword: "wc", id: "local.wc", runtime: .zsh))
        let proposal = hasProposal ? model.submit(AskWorkflowProposal(summary: "Words", manifestText: nil,
                                                                      files: ["main.sh": "print hello"], deletes: [])) : nil
        let accessibility = AskWorkspaceTestAccessibility()
        defer { accessibility.restore(); model.close() }
        let window = generationWindow(model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        try clickSheet("ask.workflow.editor.new.stop", in: window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(!model.assistant.isBusy)
        #expect(model.latestProposal?.id == proposal?.id)
        if hasProposal {
            #expect(sheetEnabled("ask.workflow.editor.new.save", in: window) == true)
            #expect(sheetEnabled("ask.workflow.editor.new.review", in: window) == true)
        } else {
            #expect(sheetElement("ask.workflow.editor.new.close", in: window) != nil)
            #expect(sheetElement("ask.workflow.editor.new.progress", in: window) == nil)
            #expect(sheetText(in: window).contains(L("ask.run.cancelled")))
        }
        #expect(await api.cancels == 1)
    }

    @Test(arguments: ["allow", "decline", "stop", "preview"])
    func approvalIsActionableInsideTheGenerationSheet(action: String) async throws {
        var proposed = manifest
        proposed["id"] = "local.wc"
        proposed["keywords"] = [["keyword": "wc"]]
        var steps: [AskWorkflowScriptedAPI.Step] = [
            .tool("workflow_propose", ["summary": "Count words", "manifest": proposed,
                                       "files": [["path": "main.sh", "content": "#!/bin/zsh\nprint hello\n"]]])
        ]
        if action == "stop" { steps.append(.tool(AskWorkflowAuthorTools.test, ["inputs": [["query": "hello"]]])) }
        steps.append(.reply("Done"))
        let api = AskWorkflowScriptedAPI(steps)
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture, api: api, askBeforeTesting: action == "stop")
        model.autoTest = false
        #expect(model.generate(description: "Count words", name: "", keyword: "wc", id: "local.wc", runtime: .zsh))
        let accessibility = AskWorkspaceTestAccessibility()
        defer { accessibility.restore(); model.close() }
        if action == "stop" {
            await waitFor { model.assistant.pendingPermission?.function.name == AskWorkflowAuthorTools.test }
            try #require(model.assistant.pendingPermission?.function.name == AskWorkflowAuthorTools.test)
            let window = generationWindow(model)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            try clickSheet("ask.workflow.editor.new.stop", in: window)
            try await SettingsBehaviorTestSupport.wait { !model.assistant.isBusy }
            #expect(model.assistant.pendingPermission == nil && model.latestProposal?.tests.isEmpty == true)
            return
        }
        await waitFor { !model.assistant.isBusy }
        let proposalID = try #require(model.latestProposal?.id)
        let test = Task { await model.testLatestProposal([.init(query: "hello")]) }
        defer { test.cancel() }
        await waitFor { model.pendingRun != nil }
        try #require(model.pendingRun?.proposalID == proposalID)
        var dismissed = false
        let window = generationWindow(model) { dismissed = true }
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(sheetEnabled("ask.workflow.assistant.allow", in: window) == true)
        #expect(sheetEnabled("ask.workflow.assistant.decline", in: window) == true)
        try clickSheet("ask.workflow.assistant." + action, in: window)
        if action == "preview" {
            #expect(dismissed && model.previewingProposal == proposalID)
            #expect(model.pendingRun != nil, "viewing changes never approves execution")
            return
        }
        _ = await test.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.pendingRun == nil && model.pendingRunContinuation == nil)
        #expect(model.latestProposal?.tests.count == (action == "allow" ? 1 : 0))
        #expect(sheetElement("ask.workflow.assistant.allow", in: window) == nil)
        #expect(sheetEnabled("ask.workflow.editor.new.review", in: window) == true)
    }

    private func generationWindow(_ model: AskWorkflowEditorModel, done: @escaping () -> Void = {}) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AskWorkflowNewSheet(model: model, mode: .assistant,
                                                                         generating: true, done: done))
        window.orderFront(nil)
        return window
    }

    private func sheetNodes(in window: NSWindow) -> [NSObject] {
        var seen = Set<ObjectIdentifier>()
        func visit(_ node: NSObject) -> [NSObject] {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return [] }
            let children = sheetValue(node, "accessibilityChildren") as? [NSObject] ?? []
            return [node] + children.flatMap(visit)
        }
        return visit(window) + (window.contentView.map(visit) ?? [])
    }

    private func sheetValue(_ node: NSObject, _ key: String) -> Any? {
        node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
    }

    private func sheetElement(_ identifier: String, in window: NSWindow) -> NSObject? {
        sheetNodes(in: window).first { sheetValue($0, "accessibilityIdentifier") as? String == identifier }
    }

    private func sheetEnabled(_ identifier: String, in window: NSWindow) -> Bool? {
        sheetElement(identifier, in: window).flatMap { sheetValue($0, "isAccessibilityEnabled") as? Bool }
    }

    private func sheetText(in window: NSWindow) -> String {
        sheetNodes(in: window).flatMap { node in
            ["accessibilityValue", "accessibilityLabel"].compactMap { sheetValue(node, $0) as? String }
        }.joined(separator: "\n")
    }

    private func clickSheet(_ identifier: String, in window: NSWindow) throws {
        let point = try AskWorkspaceTestAccessibility.center(identifier: identifier, in: window)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil,
                                                        eventNumber: 0, clickCount: 1,
                                                        pressure: type == .leftMouseDown ? 1 : 0))
            NSApp.sendEvent(event)
        }
    }
}
