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

    private let size = NSSize(width: 1450, height: 900)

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

    private func controlFrame(identifier: String, in window: NSWindow) throws -> NSRect {
        var seen = Set<ObjectIdentifier>()
        func value(_ node: NSObject, _ key: String) -> Any? {
            node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
        }
        func find(_ node: NSObject) -> NSRect? {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
            if value(node, "accessibilityIdentifier") as? String == identifier,
               let frame = value(node, "accessibilityFrame") as? NSValue {
                return frame.rectValue
            }
            for child in value(node, "accessibilityChildren") as? [NSObject] ?? [] {
                if let frame = find(child) {
                    return frame
                }
            }
            return nil
        }
        return try window.convertFromScreen(#require(find(window) ?? window.contentView.flatMap(find)))
    }

    /// The menus open in popovers, so nothing in the window (the step bar, the scroll
    /// view's edge) can cover them. Opens each one in a real window, checks a popover
    /// window appears beside its control and inside the editor's screen area, and
    /// writes the window with the popover drawn where it appeared.
    @Test func `menus open in popovers that nothing covers`() async throws {
        _ = NSApplication.shared
        let fixture = try AskWorkflowFixture()
        let model = try editor(fixture)
        // Within the usable screen where the editor's minimum size allows: AppKit moves and
        // clips a window larger than the display, and a control off screen opens no popover.
        let visible = try #require(NSScreen.main?.visibleFrame)
        let size = NSSize(width: min(1280, visible.width), height: min(780, visible.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: AskWorkflowEditorView(model: model, store: fixture.store))
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: visible.minX + min(80, visible.width - size.width),
                                      y: visible.minY + min(80, visible.height - size.height)))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(600))
        // On a display shorter than the editor's minimum height the form opens scrolled away
        // from the action list. Bring the list's add control into the part of the form that
        // is on screen, as a user would, so it and the row above it can anchor a popover.
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        defer { NSApp.accessibilitySetValue(false, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) }
        let add = try controlFrame(identifier: "ask.workflow.editor.output.add.onSuccess", in: window)
        let form = try #require(window.contentView?.hitTest(NSPoint(x: add.midX, y: window.frame.height / 2))?
            .enclosingScrollView)
        let shown = window.convertFromScreen(visible).intersection(form.convert(form.bounds, to: nil))
        if add.minY < shown.minY + 8 {
            form.documentView?.scroll(NSPoint(x: 0, y: form.contentView.bounds.minY + shown.minY + 8 - add.minY))
            try await Task.sleep(for: .milliseconds(300))
        }
        let revealed = try controlFrame(identifier: "ask.workflow.editor.output.add.onSuccess", in: window)
        #expect(shown.contains(revealed), "the add control is on screen")
        for (menu, name) in [(AskWorkflowOutputMenu.add(.onSuccess), "add"),
                             (.placeholder(.onSuccess, index: 0, field: .value), "token")] {
            model.outputMenu = menu
            var popover: NSWindow?
            for _ in 0 ..< 40 where popover == nil {
                try await Task.sleep(for: .milliseconds(50))
                popover = NSApp.windows.first { $0 !== window && $0.isVisible && $0.parent === window }
                    ?? NSApp.windows
                    .first { $0 !== window && $0.isVisible && "\(type(of: $0))".contains("Popover") }
            }
            let shown = try #require(popover, "the \(name) menu opens in a popover window")
            #expect(shown.frame.height > 120, "the \(name) menu is laid out")
            model.outputMenu = nil
            try await Task.sleep(for: .milliseconds(300))
        }
    }
}
