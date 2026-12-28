import AppKit
import Testing
@testable import Typeflux

@Suite("Launcher primary action", .serialized, .exclusiveUIState)
@MainActor
struct AskLauncherPrimaryActionTests {


    @Test func emptyContextAttachmentsAndToolsKeepTheirIntentWhileUnavailable() {
        let empty = AskDraft(text: " \n ", screenshot: "capture", selection: "Automatic context")
        let open = AskLauncherPrimaryAction.chat(draft: empty, canSend: false, canOpen: true, loadingAttachments: false)
        #expect(open.mode == .openChat && open.enabled)
        #expect(open.mode.symbol == "bubble.left" && open.hint.contains("↩"))
        let blocked = AskLauncherPrimaryAction.chat(draft: empty, canSend: false, canOpen: false,
                                                    loadingAttachments: false)
        #expect(blocked.mode == .openChat && !blocked.enabled)
        #expect(blocked.hint == L("ask.openChat.wait"))
        let attachments = AskDraft(attachments: [.init(kind: .file, name: "file", text: "text")])
        for draft in [AskDraft(text: "Question"), attachments] {
            let send = AskLauncherPrimaryAction.chat(draft: draft, canSend: true, canOpen: true,
                                                     loadingAttachments: false)
            #expect(send.mode == .askAI && send.enabled && send.mode.symbol == "arrow.up")
            let waiting = AskLauncherPrimaryAction.chat(draft: draft, canSend: false, canOpen: false,
                                                        loadingAttachments: true)
            #expect(waiting.mode == .askAI && !waiting.enabled)
        }
        let tools = AskLauncherPrimaryAction.chat(draft: AskDraft(skills: ["skill"]), canSend: false,
                                                  canOpen: true, loadingAttachments: false)
        #expect(tools.mode == .askAI && !tools.enabled && tools.hint == L("ask.launcher.action.input"))
    }

    @Test func localResultsDescribeTheActualActionEvenWhenChatIsUnavailable() throws {
        let chat = AskLauncherPrimaryAction(mode: .askAI, enabled: false)
        let apps = AskTestAppIndex(AskTestAppIndex.sample.entries)
        let files = AskTestFileIndex.sample
        for query in ["1+1", "2024", "wx", "hetong", "invoice"] {
            let results = try #require(AskQuickResults.resolve(text: query, previous: nil, chinese: true,
                                                               calculator: true,
                                                               sources: .init(apps: apps, files: files)))
            var mutable = results
            for index in mutable.rows.indices {
                mutable.highlighted = index
                let action = AskLauncherPrimaryAction.quickResult(mutable, pending: false, chat: chat)
                if mutable.highlightedRow == .askAI { #expect(action == chat) } else {
                    #expect(action.enabled == mutable.isEnabled(mutable.highlightedRow))
                    #expect(action.mode.symbol == "return" && action.mode.shortcut == nil)
                    #expect(!action.title.isEmpty)
                }
                let pending = AskLauncherPrimaryAction.quickResult(mutable, pending: true, chat: chat)
                #expect(pending.mode == action.mode && !pending.enabled)
                #expect(pending.hint == L("ask.launcher.action.wait"))
            }
        }
        var features = AskQuickResults(apps: [], lead: false)
        features.features = [.init(keyword: .init(keyword: "fy", pluginID: AskTranslatePlugin.id),
                                   title: "Translate", detail: "", symbol: "character")]
        features.highlighted = 0
        #expect(AskLauncherPrimaryAction.quickResult(features, pending: false, chat: chat).title == "Translate")
        let browser = try #require(AskQuickResults.addingBrowsers([
            .init(id: "tab", kind: .tab, browser: .safari, title: "Example", url: "https://example.com")
        ], to: nil))
        var selectedBrowser = browser
        selectedBrowser.highlighted = 0
        let browserAction = AskLauncherPrimaryAction.quickResult(selectedBrowser, pending: false, chat: chat)
        #expect(browserAction.title == L("ask.quick.action.open"))
    }

    @Test func keywordPhasesNeverFallThroughToChat() {
        let copy = AskPluginAction(kind: .copy("result"), title: "Copy result", symbol: "doc", shortcut: .enter)
        let plan = AskPluginPlan(mode: .onSubmit, title: "Translate")
        let output = AskPluginOutput(body: "result", original: "input", meta: [], source: "test", actions: [copy])
        var display = AskPluginDisplay(title: "Translate", symbol: "character", phase: .waiting, offersAskAI: false)
        #expect(!AskLauncherPrimaryAction.plugin(display, current: false, canAskAI: true).enabled)
        let runnable = AskLauncherPrimaryAction.plugin(display, current: false, canAskAI: false,
                                                       canRunWithoutInput: true)
        #expect(runnable.enabled && runnable.mode == .execute(L("ask.launcher.action.run", "Translate")))
        for phase in [AskPluginSession.Phase.ready(plan), .running(plan), .done(plan, output),
                      .failed(plan, .init(message: "failed")), .failed(plan, .init(message: "failed", retry: false)),
                      .failed(plan, .init(message: "failed", retry: false, actions: [copy]))] {
            display.phase = phase
            for current in [false, true] {
                let action = AskLauncherPrimaryAction.plugin(display, current: current, canAskAI: true)
                #expect(action.mode.symbol == "return")
                if !current { #expect(!action.enabled) }
            }
        }
        display.phase = .done(plan, output)
        #expect(AskLauncherPrimaryAction.plugin(display, current: true, canAskAI: false).title == "Copy result")
        display.phase = .running(.init(mode: .onSubmit, title: "Open", actions: [copy]))
        #expect(AskLauncherPrimaryAction.plugin(display, current: true, canAskAI: false).enabled)
        display.hint = .init(keyword: "fy", pluginID: AskTranslatePlugin.id)
        #expect(AskLauncherPrimaryAction.plugin(display, current: false, canAskAI: false).enabled)
        display.hint = .init(keyword: "chat", pluginID: AskOpenChatPlugin.id)
        #expect(AskLauncherPrimaryAction.plugin(display, current: true, canAskAI: true).mode == .openChat)
        display.highlighted = 1; display.offersAskAI = true
        #expect(AskLauncherPrimaryAction.plugin(display, current: true, canAskAI: true).mode == .askAI)
        #expect(!AskLauncherPrimaryAction.plugin(display, current: true, canAskAI: false).enabled)
    }

    @Test func translationPrimaryActionSubmitsPreviewsAndCopiesCompletedPartialResults() {
        let copy = AskTranslatePlugin.copyAction("translated", shortcut: .enter)
        let stack = AskTranslationStack(results: [.init(service: .device, name: "Device", state: .done("translated"))],
                                        source: "en", target: "fr", interface: .english, submitted: false, isLookup: false)
        var output = AskPluginOutput(body: "translated", original: "input", meta: [], source: "Device",
                                     actions: [copy], translation: stack)
        let preview = AskPluginPlan(mode: .live, title: "Translate")
        var display = AskPluginDisplay(title: "Translate", symbol: "character", phase: .done(preview, output),
                                       translation: true)
        for current in [false, true] {
            let action = AskLauncherPrimaryAction.plugin(display, current: current, canAskAI: false)
            #expect(action.enabled && action.title == L("ask.plugin.translate.title"))
        }
        display.phase = .running(preview)
        #expect(AskLauncherPrimaryAction.plugin(display, current: true, canAskAI: false).enabled)
        output.translation?.submitted = true
        display.partial = output
        display.phase = .running(.init(mode: .live, title: "Translate", values: ["submitted": "true"]))
        let copyPartial = AskLauncherPrimaryAction.plugin(display, current: true, canAskAI: false)
        #expect(copyPartial.enabled && copyPartial.title == copy.title)
        display.partial?.actions = []
        #expect(!AskLauncherPrimaryAction.plugin(display, current: true, canAskAI: false).enabled)
    }

    @Test func duplicateActivationsStillAllowAChangedTargetOrExplicitConfirmation() {
        var gate = AskLauncherActivationGate()
        var target = AskLauncherActivationGate.Target(mode: .execute("Trash"), text: "query",
                                                      selection: "file:a", confirming: false)
        let initial = gate.accept(target, now: 1)
        let duplicate = gate.accept(target, now: 1.1)
        #expect(initial && !duplicate)
        target.confirming = true
        let confirmation = gate.accept(target, now: 1.15)
        let duplicateConfirmation = gate.accept(target, now: 1.2)
        #expect(confirmation && !duplicateConfirmation)
        target.selection = "file:b"
        let nextTarget = gate.accept(target, now: 1.21)
        let later = gate.accept(target, now: 1.5)
        #expect(nextTarget && later)
        for mode in [AskLauncherChatAction.openChat, .askAI, .execute("Open")] {
            #expect(NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil) != nil)
        }
    }
}
