import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask plugin views", .exclusiveUIState)
struct AskPluginViewTests {

    private let plan = AskPluginPlan(mode: .onSubmit, title: "Translate", meta: [AskPluginMeta(text: "English")])
    private func output(_ body: String = "Hola", note: String? = nil) -> AskPluginOutput {
        AskPluginOutput(body: body, original: "Hello", meta: [], source: "On this Mac", note: note, actions: [
            AskPluginAction(kind: .copy(body), title: "Copy", symbol: "doc", shortcut: .enter),
            AskPluginAction(kind: .writeBack(body), title: "Replace", symbol: "arrow", shortcut: .optionEnter)
        ])
    }

    private func display(_ phase: AskPluginSession.Phase, hint: AskKeyword? = nil, previous: AskPluginOutput? = nil,
                         comparing: Bool = false, highlighted: Int = 0) -> AskPluginDisplay {
        AskPluginDisplay(hint: hint, title: "Translate", symbol: "translate", phase: phase, previous: previous,
                         comparing: comparing, highlighted: highlighted)
    }

    @Test func theHintSaysWhatTheKeysDo() {
        #expect(AskPluginResultsView.hint(for: display(.waiting, hint: AskTranslatePlugin.keywords[0], highlighted: 1))
            == L("ask.plugin.hint.keyword"))
        #expect(AskPluginResultsView.hint(for: display(.waiting, hint: AskTranslatePlugin.keywords[0]))
            == L("ask.plugin.hint.keyword.enter"), "Return enters the highlighted keyword, and the bar says so")
        #expect(AskPluginResultsView.hint(for: display(.ready(plan), highlighted: 1)) == L("ask.launcher.hint"))
        #expect(AskPluginResultsView.hint(for: display(.waiting)).isEmpty, "esc closing goes without saying")
        #expect(AskPluginResultsView.hint(for: display(.ready(plan))) == L("ask.plugin.hint.ready"))
        #expect(AskPluginResultsView.hint(for: display(.running(plan))) == L("ask.plugin.hint.running"))
        #expect(AskPluginResultsView.hint(for: display(.done(plan, output())))
            == L("ask.plugin.hint.done", "Copy", "Replace") + " · " + L("ask.plugin.hint.askAI"))
        #expect(AskPluginResultsView.hint(for: display(.failed(plan, AskPluginFailure(message: "x")))) == L("ask.plugin.hint.failed"))
        #expect(AskPluginResultsView.hint(for: display(.failed(plan, AskPluginFailure(message: "x", retry: false)))).isEmpty)
        #expect(AskPluginResultsView.key(.enter) == "↩" && AskPluginResultsView.key(.optionEnter) == "⌥↩")
        #expect(AskPluginResultsView.key(.commandR) == "⌘R" && AskPluginResultsView.key(.commandD) == "⌘D")
        #expect(AskPluginResultsView.key(nil) == nil)
        #expect(AskPluginResultsView.key(.commandC) == "⌘C")
        #expect(display(.done(plan, output())).output?.body == "Hola")
        #expect(display(.waiting).output == nil && display(.waiting, highlighted: 1).asksAI)
    }

    @Test func chatHintsAvoidRepeatingTheActionButStillExplainAskAI() {
        let action = AskPluginAction(kind: .openChat, title: "Open chat", symbol: "macwindow", shortcut: .enter)
        let chat = AskPluginPlan(mode: .onSubmit, title: "Open chat", actions: [action])
        let hints: [AskKeyword?] = [AskOpenChatPlugin.keywords[0], nil]
        for hint in hints {
            #expect(AskPluginResultsView.hint(for: display(.ready(chat), hint: hint)).isEmpty)
            #expect(AskPluginResultsView.hint(for: display(.ready(chat), hint: hint, highlighted: 1))
                == L("ask.launcher.hint"))
        }
        #expect(AskPluginResultsView.rowHint(for: action) == "↩")
        #expect(AskPluginResultsView.rowHint(for: nil) == "↩")
        #expect(AskPluginResultsView.rowHint(for: output().action(for: .enter)) == "Copy  ↩")
    }

    @Test func hintsFollowThePluginsKeysAndActions() throws {
        let url = try #require(URL(string: "https://example.com/?q=x"))
        let search = AskPluginPlan(mode: .onSubmit, title: "Search", actions: [
            AskPluginAction(kind: .open(url), title: "Open", symbol: "safari", shortcut: .enter),
            AskPluginAction(kind: .copy(url.absoluteString), title: "Copy link", symbol: "link", shortcut: .commandC)
        ])
        var shown = display(.ready(search))
        shown.optionName = "Engine"
        #expect(AskPluginResultsView.hint(for: shown) == [L("ask.plugin.hint.action", "Open"), L("ask.plugin.hint.copy", "Copy link"),
                                                           L("ask.plugin.hint.option", "Engine"), L("ask.plugin.hint.askAI")]
                .joined(separator: " · "))
        shown.phase = .ready(plan)
        #expect(AskPluginResultsView.hint(for: shown) == L("ask.plugin.hint.ready") + " · " + L("ask.plugin.hint.option", "Engine"))
        let copyOnly = AskPluginOutput(body: "x", original: "y", meta: [], source: "s",
                                       actions: [AskPluginAction(kind: .copy("x"), title: "Copy", symbol: "doc", shortcut: .enter)])
        #expect(AskPluginResultsView.hint(for: display(.done(plan, copyOnly)))
            == L("ask.plugin.hint.action", "Copy") + " · " + L("ask.plugin.hint.askAI"))
        #expect(search.action(for: .commandC)?.title == "Copy link" && plan.action(for: .commandC) == nil)
    }

}
