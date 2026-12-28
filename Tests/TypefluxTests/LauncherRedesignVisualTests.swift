import AppKit
import Foundation
import Testing
@testable import Typeflux

@Suite("Launcher workflow test outcomes", .serialized, .exclusiveUIState)
@MainActor
// swiftlint:disable:next type_body_length
struct LauncherRedesignVisualTests {
    private static let script = """
    #!/usr/bin/env python3
    # The typed text is the first argument; the selection and the source app arrive as JSON on stdin.
    import json
    import sys

    request = json.loads(sys.stdin.readline() or "{}")
    query = sys.argv[1] if len(sys.argv) > 1 else ""
    text = query or request.get("selection") or ""

    words = len(text.split())
    print(f"{len(text)} characters, {words} words")
    print(f"avg {len(text) / words:.1f} per word")

    """

    private let manifest: [String: Any] = [
        "schema": 1, "id": "local.python", "name": "Python · 输出文本", "description": "统计文字的字数和词数",
        "keywords": [["keyword": "wf"], ["keyword": "wc", "title": "只数字数", "options": ["mode": "chars"]]],
        "input": ["argument": "optional", "selection": "ifEmpty"], "run": ["mode": "onSubmit", "timeoutSeconds": 30],
        "command": ["runtime": "python3", "script": "main.py", "args": ["{query}"]], "output": "text",
        "env": ["LANG": "en_US.UTF-8"]
    ]

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0 ..< 1500 where !condition() {
            try? await Task.sleep(for: .milliseconds(4))
        }
    }

    private func workflows(_ fixture: AskWorkflowFixture) throws {
        try fixture.write("local.python", manifest: manifest, files: ["main.py": Self.script, "README.md": "# wf\n"],
                          executable: ["main.py"])
        try fixture.write("local.fx", manifest: AskWorkflowFixture.inline(
            "local.fx", keyword: "fx", script: "print 1", extra: ["name": "汇率换算"]
        ))
        try fixture.write("local.ip", manifest: AskWorkflowFixture.inline(
            "local.ip", keyword: "ip", script: "print 1", extra: ["name": "本机 IP"]
        ))
        fixture.store.reload()
        for id in ["local.python", "local.fx", "local.ip"] {
            fixture.store.trust(id)
        }
        fixture.store.setEnabled("local.ip", false)
    }

    private func editor(_ fixture: AskWorkflowFixture,
                        api: any AskAPI = AskWorkflowScriptedAPI([])) throws -> AskWorkflowEditorModel {
        try workflows(fixture)
        let defaults = try #require(UserDefaults(suiteName: "gul229-visual-\(UUID().uuidString)"))
        let assistant = AskWorkflowAssistant(dependencies: .init(
            api: api, session: { ("owner", "token") }, deviceId: "device",
            modelLibrary: AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false), defaults: defaults
        ))
        let model = AskWorkflowEditorModel(store: fixture.store, settings: fixture.settings, assistant: assistant,
                                           tester: AskWorkflowTester(home: fixture.home.path))
        model.staging = AskWorkflowStaging(root: fixture.home.appendingPathComponent("drafts"))
        model.watchInterval = 0
        model.open("local.python")
        model.testQuery = "hello world"
        return model
    }

    @Test func `failing test and assistant proposal`() async throws {
        var fixed = Self.script.replacingOccurrences(
            of: "print(f\"avg {len(text) / words:.1f} per word\")",
            with: "if words:\n    print(f\"avg {len(text) / words:.1f} per word\")"
        )
        fixed += ""
        let api = AskWorkflowScriptedAPI([
            .tool("workflow_propose", ["summary": "输入为空时 words 是 0，第 12 行会除零。空文本时只输出计数。",
                                       "manifest": manifest, "files": [["path": "main.py", "content": fixed]]]),
            .reply("改好了：空输入时跳过平均值。")
        ])
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture, api: api)
        model.step = .script
        model.selectedFile = "main.py"
        model.testQuery = ""
        model.runTest()
        await waitFor { !model.isTesting && !model.results.isEmpty }
        #expect(model.results.last?.succeeded == false)
        model.assistant.send("修复测试输入为空时的除零错误")
        await waitFor { !model.assistant.isBusy }
        model.testQuery = "hello world"
        model.runTest()
        await waitFor { !model.isTesting && model.results.count > 1 }
    }
}
