import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Workflow output and actions", .serialized, .exclusiveUIState)
@MainActor
struct WorkflowOutputActionsVisualTests {
    static let script = """
    #!/usr/bin/env python3
    # Prints the conversion, then the rate.
    import sys

    query = sys.argv[1] if len(sys.argv) > 1 else "100 usd jpy"
    amount = float(query.split()[0]) if query.split() else 100
    print(f"{amount:g} USD = {amount * 149.123:,.2f} JPY")
    print("1 USD = 149.123 JPY")

    """

    let manifest: [String: Any] = [
        "schema": 1, "id": "local.fx", "name": "汇率换算", "description": "实时汇率", "version": "1.0.0",
        "keywords": [["keyword": "fx"], ["keyword": "rate", "title": "汇率表", "options": ["to": "usd,eur,jpy"]]],
        "input": ["argument": "optional", "selection": "ifEmpty"], "run": ["mode": "onSubmit", "timeoutSeconds": 10],
        "command": ["runtime": "python3", "script": "main.py", "args": ["{query}"]],
        "output": [
            "display": "text",
            "onSuccess": [["action": "copy", "value": "{output.line1}"],
                          ["action": "notify", "title": "汇率换算", "body": "{output}"]]
        ]
    ]

    func wait(_ condition: () -> Bool) async {
        for _ in 0 ..< 1500 where !condition() {
            try? await Task.sleep(for: .milliseconds(4))
        }
    }

    private func editor(_ fixture: AskWorkflowFixture) throws -> AskWorkflowEditorModel {
        try fixture.write("local.fx", manifest: manifest, files: ["main.py": Self.script], executable: ["main.py"])
        try fixture.write("local.python", manifest: AskWorkflowFixture.inline(
            "local.python", keyword: "wf", script: "print 1", extra: ["name": "Python · 输出文本"]
        ))
        try fixture.write("local.ip", manifest: AskWorkflowFixture.inline(
            "local.ip", keyword: "ip", script: "print 1", extra: ["name": "本机 IP"]
        ))
        fixture.store.reload()
        for id in ["local.fx", "local.python", "local.ip"] {
            fixture.store.trust(id)
        }
        fixture.store.setEnabled("local.ip", false)
        let defaults = try #require(UserDefaults(suiteName: "gul230-visual-\(UUID().uuidString)"))
        let assistant = AskWorkflowAssistant(dependencies: .init(
            api: AskWorkflowScriptedAPI([]), session: { ("owner", "token") }, deviceId: "device",
            modelLibrary: AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false), defaults: defaults
        ))
        let model = AskWorkflowEditorModel(store: fixture.store, settings: fixture.settings, assistant: assistant,
                                           tester: AskWorkflowTester(home: fixture.home.path))
        model.staging = AskWorkflowStaging(root: fixture.home.appendingPathComponent("drafts"))
        model.watchInterval = 0
        model.open("local.fx")
        model.testQuery = "100 usd jpy"
        model.step = .output
        return model
    }

    @Test func `output step, menus and test panel`() async throws {
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture)
        #expect(model.draft?.manifest?.output.onSuccess.count == 2)
        model.runTest()
        await wait { !model.isTesting && !model.results.isEmpty }
        #expect(model.results.last?.succeeded == true)
        #expect(model.results.last?.actionOutcomes.map(\.status) == [.skipped(nil), .skipped(nil)])
    }

}
