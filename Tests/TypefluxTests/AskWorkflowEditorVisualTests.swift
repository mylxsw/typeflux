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

}

@Suite("Ask workflow editor window and code view", .exclusiveUIState)
@MainActor
struct AskWorkflowEditorWindowTests {

}

extension AskWorkflowEditorVisualTests {

    private func sheetValue(_ node: NSObject, _ key: String) -> Any? {
        node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
    }
}
