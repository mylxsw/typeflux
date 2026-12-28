import AppKit
import Combine
import SwiftUI
import Foundation
import SwiftUI
import Testing
@testable import Typeflux

/// What the model's sources return, changed by the tests.
final class HelpModelTestState {
    var keywords: [AskKeyword] = [HelpCatalogTests.translate, HelpCatalogTests.polish,
                                  HelpCatalogTests.summarize, HelpCatalogTests.lock]
    var permissions: [HelpPermissionStatus] = []
    var refreshes = 0
}

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct HelpGuideModelTests {
    /// Records what the guide asked the app to do.
    final class Recorder {
        var closes = 0
        var tried: [(AskKeyword, String)] = []
        var asked: [String] = []
        var launcherOpens = 0
        var settings: [HelpSettingsDestination] = []
        var fixed: [PrivacyGuard.PermissionID] = []
        var feedback: [FeedbackDestination] = []
        var urls: [URL] = []
    }

    struct Harness {
        let model: HelpGuideModel
        let settings: SettingsStore
        let center: NotificationCenter
        let workflows: PassthroughSubject<Void, Never>
        let recorder: Recorder
        let state: HelpModelTestState
    }

    @Test func `chat introduction shows the launcher keyword in both appearances`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            AppLocalization.shared.setLanguage(.simplifiedChinese)
            let kit = try harness()
            kit.model.prepare(query: "")
            kit.model.showAction(.chat)
            for dark in [false, true] {
                try await SettingsBehaviorTestSupport.withWindow(
                    HelpWindowView(model: kit.model).environment(\.colorScheme, dark ? .dark : .light),
                    width: 1120, height: 740
                ) { _, host in
                    try await SettingsBehaviorTestSupport.wait {
                        SettingsBehaviorTestSupport.contains(L("help.action.chat.step2.title"), in: host)
                    }
                }
            }
        }
    }

    @Test func `opening a shortcut search result preserves its scroll destination`() throws {
        let kit = try harness()
        kit.model.prepare(query: "")
        #expect(HelpSearch.search("cmd /", in: kit.model.catalog).shortcuts.contains { $0.id == "chat.commandsMenu" })
        let shortcut = try #require(kit.model.catalog.shortcuts.first { $0.id == "clipboard.paste" })
        kit.model.query = "clipboard"
        kit.model.open(.shortcut(shortcut))
        #expect(kit.model.page == .shortcuts && kit.model.query.isEmpty)
        #expect(kit.model.selectedShortcutID == shortcut.id)
        kit.model.open(.command(HelpCommand(name: "/help", title: "Help")))
        #expect(kit.model.selectedShortcutID == "commands")
    }

    func harness(coreUsage: @escaping @MainActor () -> [HelpCoreAction: Int] = { [:] },
                 recordCoreAction: @escaping @MainActor (HelpCoreAction) -> Void = { _ in }) throws -> Harness {
        let defaults = try #require(UserDefaults(suiteName: "help-model-" + UUID().uuidString))
        let settings = SettingsStore(defaults: defaults)
        let center = NotificationCenter()
        let workflows = PassthroughSubject<Void, Never>()
        let state = HelpModelTestState()
        let model = HelpGuideModel(sources: .init(
            keywords: { _ in state.keywords.map { HelpCatalogTests.source($0, selection: true) } },
            usage: { [:] },
            settings: settings,
            permissions: { state.permissions },
            refreshWorkflows: { state.refreshes += 1 },
            workflowChanges: workflows.eraseToAnyPublisher(),
            coreUsage: coreUsage,
            recordCoreAction: recordCoreAction
        ), center: center)
        let recorder = Recorder()
        model.actions = .init(
            close: { recorder.closes += 1 },
            tryKeyword: { recorder.tried.append(($0, $1)) },
            askAI: { recorder.asked.append($0) },
            openLauncher: { recorder.launcherOpens += 1 },
            openSettings: { recorder.settings.append($0) },
            fixPermission: { recorder.fixed.append($0) },
            openFeedback: { recorder.feedback.append($0) },
            openURL: { recorder.urls.append($0) }
        )
        return Harness(model: model, settings: settings, center: center, workflows: workflows,
                       recorder: recorder, state: state)
    }

    func settle() async {
        for _ in 0 ..< 5 { await Task.yield() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    @Test func `opening starts fresh on the start page or searching`() async throws {
        let kit = try harness()
        kit.model.page = .faq
        kit.model.filter = .system
        kit.model.prepare(query: "")
        #expect(kit.model.page == .start && kit.model.filter == nil && kit.model.isPresented)
        #expect(kit.model.catalog.keywords.count == 4)
        #expect(kit.model.selectedKeywordID == HelpCatalogTests.translate.pluginID + ":fy")
        await settle()
        #expect(kit.state.refreshes == 1, "workflows are read again each time the guide opens")
        kit.model.prepare(query: "rw")
        #expect(kit.model.isSearching && kit.model.query == "rw")
        #expect(kit.model.searchItems.first == .keyword(kit.model.catalog.keywords[1]))
    }

    @Test func `changed shortcuts keywords and workflows show at once while presented`() async throws {
        let kit = try harness()
        kit.model.prepare(query: "")
        #expect(kit.model.catalog.shortcuts(in: .global).first { $0.target == .action(.openHelp) }?.keys == nil)
        kit.settings.setHotkey(HelpCatalogTests.controlOptionR, for: .openHelp)
        // The store posts on the default center; the model listens to the one it was given.
        kit.center.post(name: .hotkeySettingsDidChange, object: nil)
        await settle()
        #expect(kit.model.catalog.shortcuts(in: .global).first { $0.target == .action(.openHelp) }?.keys
            == ["⌃", "⌥", "R"])
        kit.state.keywords.append(HelpCatalogTests.workflow)
        kit.workflows.send(())
        await settle()
        #expect(kit.model.catalog.keywords(in: .mine).map(\.keyword.keyword) == ["ip"])
        kit.state.keywords.append(HelpCatalogTests.japanese)
        kit.center.post(name: .askLauncherSearchSettingsDidChange, object: nil)
        await settle()
        #expect(kit.model.catalog.keywords(in: .mine).count == 2)
        kit.model.dismissed()
        kit.state.keywords = []
        kit.center.post(name: .askLauncherSearchSettingsDidChange, object: nil)
        await settle()
        #expect(kit.model.catalog.keywords.count == 6, "a closed guide does not rebuild")
    }

    @Test func `escape clears the search before closing`() throws {
        let kit = try harness()
        kit.model.prepare(query: "fy")
        #expect(kit.model.handle(.escape) && kit.model.query.isEmpty && kit.recorder.closes == 0)
        #expect(kit.model.handle(.escape) && kit.recorder.closes == 1)
    }

    @Test func `command numbers switch pages and find focuses the field`() throws {
        let kit = try harness()
        kit.model.prepare(query: "x")
        let request = kit.model.focusRequest
        #expect(kit.model.handle(.page(3)) && kit.model.page == .shortcuts && !kit.model.isSearching)
        #expect(!kit.model.handle(.page(9)))
        #expect(kit.model.handle(.find) && kit.model.focusRequest == request + 1)
    }

    @Test func `arrows move through keywords and return tries the selected one`() throws {
        let kit = try harness()
        kit.model.prepare(query: "")
        #expect(!kit.model.handle(.down), "the start page has no list to move through")
        kit.model.show(.keywords)
        #expect(kit.model.handle(.down))
        #expect(kit.model.selectedKeyword?.keyword == HelpCatalogTests.polish)
        kit.model.handle(.up)
        kit.model.handle(.up)
        #expect(kit.model.selectedKeyword?.keyword == HelpCatalogTests.translate)
        #expect(kit.model.handle(.enter))
        #expect(kit.recorder.closes == 0 && kit.recorder.tried.map(\.0) == [HelpCatalogTests.translate])
        #expect(kit.recorder.tried.first?.1 == "")
        #expect(kit.model.handle(.commandEnter) && kit.recorder.tried.count == 2)
    }

    @Test func `an unavailable keyword is not tried`() throws {
        let kit = try harness()
        kit.model.prepare(query: "")
        var keyword = try #require(kit.model.catalog.keywords.first)
        keyword.keyword.enabled = false
        kit.model.tryKeyword(keyword, argument: "hello")
        #expect(kit.recorder.tried.isEmpty && kit.recorder.closes == 0)
        kit.model.tryKeyword(try #require(kit.model.catalog.keywords.first), argument: "hello")
        #expect(kit.recorder.tried.first?.1 == "hello")
    }

    @Test func `search results move and open where they belong`() throws {
        let kit = try harness()
        kit.model.prepare(query: "s")
        let items = kit.model.searchItems
        #expect(items.count > 1)
        #expect(kit.model.handle(.down) && kit.model.searchFocus == 1)
        for _ in 0 ..< items.count + 2 { kit.model.handle(.down) }
        #expect(kit.model.searchFocus == items.count - 1)
        kit.model.query = "rw"
        #expect(kit.model.searchFocus == 0, "a new query starts at the top")
        #expect(kit.model.handle(.enter))
        #expect(kit.model.page == .keywords && !kit.model.isSearching)
        #expect(kit.model.selectedKeyword?.keyword == HelpCatalogTests.polish)
        kit.model.query = "cmd k"
        #expect(kit.model.handle(.enter) && kit.model.page == .shortcuts)
        let question = try #require(kit.model.catalog.questions.last)
        kit.model.open(.question(question))
        #expect(kit.model.page == .faq && kit.model.openQuestionID == question.id)
        kit.model.open(.command(HelpCommand(name: "/help", title: "")))
        #expect(kit.model.page == .shortcuts)
    }

    @Test func `nothing found offers the question to the AI`() throws {
        let kit = try harness()
        kit.model.prepare(query: "  sync to my phone ")
        #expect(kit.model.searchResults.isEmpty && !kit.model.handle(.enter))
        #expect(kit.model.handle(.commandEnter))
        #expect(kit.recorder.asked == ["sync to my phone"] && kit.recorder.closes == 0)
        #expect(kit.model.query == "  sync to my phone " && kit.model.isPresented)
        kit.model.query = ""
        kit.model.askAI()
        #expect(kit.recorder.asked.count == 1)
    }

    @Test func `a missing permission marks the questions it explains`() throws {
        let kit = try harness()
        kit.state.permissions = [
            HelpPermissionStatus(id: .microphone, title: "Mic", detail: "", granted: true),
            HelpPermissionStatus(id: .accessibility, title: "AX", detail: "Required", granted: false)
        ]
        kit.model.prepare(query: "")
        #expect(kit.model.missingPermissions.map(\.id) == [.accessibility])
        #expect(kit.model.relevantQuestions.map(\.id) == ["voiceNoResponse", "textNotInserted"])
        #expect(kit.model.openQuestionID == "voiceNoResponse", "the first likely answer is open")
        let unrelated = try #require(kit.model.catalog.questions.first { $0.id == "privacy" })
        #expect(!kit.model.isRelevant(unrelated))
        kit.model.toggleQuestion("voiceNoResponse")
        #expect(kit.model.openQuestionID == nil)
        kit.model.fix(.accessibility)
        #expect(kit.recorder.fixed == [.accessibility] && kit.recorder.closes == 0)
        kit.state.permissions[1].granted = true
        kit.model.reloadPermissions()
        #expect(kit.model.missingPermissions.isEmpty && kit.model.relevantQuestions.isEmpty)
    }

    @Test func `filters keep a visible selection`() throws {
        let kit = try harness()
        kit.model.prepare(query: "")
        kit.model.show(.keywords)
        kit.model.setFilter(.system)
        #expect(kit.model.visibleKeywords.map(\.keyword) == [HelpCatalogTests.lock])
        #expect(kit.model.selectedKeyword?.keyword == HelpCatalogTests.lock)
        kit.model.setFilter(nil)
        #expect(kit.model.selectedKeyword?.keyword == HelpCatalogTests.lock, "a selection still visible stays")
        kit.model.showKeyword(HelpCatalogTests.polish.pluginID + ":rw")
        #expect(kit.model.page == .keywords && kit.model.selectedKeyword?.keyword == HelpCatalogTests.polish)
    }

    @Test func `actions on every page keep the guide and its navigation state open`() throws {
        let kit = try harness()
        let controller = HelpWindowController(settingsStore: kit.settings, model: kit.model)
        kit.model.actions.close = { [weak controller] in kit.recorder.closes += 1; controller?.dismiss() }
        controller.show(query: "")
        defer { controller.dismiss() }
        let window = try #require(controller.presentedWindow)
        let keyword = try #require(kit.model.selectedKeyword)
        for page in HelpPage.allCases {
            kit.model.show(page)
            let selectedID = kit.model.selectedKeywordID
            kit.model.openSettings(.shortcuts)
            kit.model.open(HelpGuideModel.documentationURL)
            kit.model.fix(.accessibility)
            kit.model.openLauncher()
            kit.model.tryKeyword(keyword, argument: "hello world")
            for choice in FeedbackDestination.allCases { kit.model.openFeedback(choice) }
            #expect(kit.model.page == page && kit.model.selectedKeywordID == selectedID)
            kit.model.query = "  sync to my phone "
            kit.model.askAI()
            #expect(kit.model.query == "  sync to my phone ")
            #expect(controller.presentedWindow === window && kit.model.isPresented)
            #expect(kit.recorder.closes == 0)
        }
        #expect(kit.recorder.launcherOpens == HelpPage.allCases.count)
        #expect(kit.recorder.tried.count == HelpPage.allCases.count)
        #expect(kit.recorder.settings.count == HelpPage.allCases.count)
        #expect(kit.recorder.feedback == HelpPage.allCases.flatMap { _ in FeedbackDestination.allCases })
        #expect(kit.recorder.urls.allSatisfy { $0 == HelpGuideModel.documentationURL })
        kit.model.query = ""
        kit.model.handle(.escape)
        #expect(kit.recorder.closes == 1 && !controller.isPresented && !kit.model.isPresented)
    }

    @Test(arguments: InterfaceStyle.allCases)
    func `the start page teaches each core action and tries it`(style: InterfaceStyle) async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            let kit = try harness()
            kit.model.prepare(query: "")
            try await SettingsBehaviorTestSupport.withWindow(
                HelpWindowView(model: kit.model).environment(\.interfaceStyle, style), width: 1120, height: 740
            ) { _, host in
                let ui = SettingsBehaviorTestSupport.self
                try await ui.wait { ui.contains(HelpCoreAction.voice.steps[0].title, in: host) }
                try ui.button(HelpCoreAction.launcher.verb + " " + HelpCoreAction.launcher.name, in: host).press()
                #expect(kit.model.selectedAction == .launcher)
                try await ui.wait { ui.contains(HelpCoreAction.launcher.steps[0].title, in: host) }
                try ui.button(HelpCoreAction.launcher.tryTitle, in: host).press()
                #expect(kit.recorder.launcherOpens == 1 && kit.recorder.closes == 0)
            }
        }
    }

    @Test func `opening starts on the first core action not tried and clears practice`() throws {
        var usage: [HelpCoreAction: Int] = [.voice: 3, .launcher: 1]
        let kit = try harness(coreUsage: { usage })
        kit.model.tryAction(.voice)
        kit.model.prepare(query: "")
        #expect(kit.model.selectedAction == .ring && kit.model.nextAction == .ring)
        #expect(kit.model.learnedActionCount == 2 && kit.model.practicingAction == nil)
        usage = Dictionary(uniqueKeysWithValues: HelpCoreAction.allCases.map { ($0, 1) })
        kit.model.prepare(query: "")
        #expect(kit.model.nextAction == nil && kit.model.selectedAction == .voice)
        #expect(kit.model.learnedActionCount == HelpCoreAction.allCases.count)
    }

    @Test func `core actions try in place or through the launcher`() throws {
        var recorded: [HelpCoreAction] = []
        let kit = try harness(recordCoreAction: { recorded.append($0) })
        kit.model.prepare(query: "")
        kit.model.tryAction(.voice)
        #expect(kit.model.practicingAction == .voice)
        kit.model.tryAction(.voice)
        #expect(kit.model.practicingAction == nil, "the same button ends the practice")
        kit.model.tryAction(.ring)
        #expect(kit.model.practicingAction == .ring)
        kit.model.showAction(.chat)
        #expect(kit.model.practicingAction == nil && kit.model.selectedAction == .chat)
        kit.model.tryAction(.launcher)
        kit.model.tryAction(.chat)
        #expect(kit.recorder.launcherOpens == 2 && kit.model.practicingAction == nil)
        kit.model.recordPractice(.ring)
        #expect(recorded == [.ring])
    }

    @Test func `showing an action from another page returns to the start page`() throws {
        let kit = try harness()
        kit.model.prepare(query: "")
        kit.model.tryAction(.voice)
        kit.model.show(.faq)
        kit.model.query = "x"
        kit.model.showAction(.voice)
        #expect(kit.model.page == .start && !kit.model.isSearching)
        #expect(kit.model.practicingAction == .voice, "coming back to the same action keeps its practice")
    }

    @Test func `search results choose the window a shortcut lives in`() throws {
        let kit = try harness()
        kit.model.prepare(query: "")
        let inChat = try #require(kit.model.catalog.shortcuts(in: .chat).first)
        kit.model.open(.shortcut(inChat))
        #expect(kit.model.shortcutContext == .section(.chat))
        let global = try #require(kit.model.catalog.shortcuts(in: .global).first)
        kit.model.open(.shortcut(global))
        #expect(kit.model.shortcutContext == .section(.chat), "global shortcuts stay on their cards above")
        #expect(kit.model.selectedShortcutID == global.id)
        kit.model.open(.command(HelpCommand(name: "/help", title: "")))
        #expect(kit.model.shortcutContext == .commands)
    }

    @Test func `questions a missing permission explains come first`() throws {
        let kit = try harness()
        kit.state.permissions = [HelpPermissionStatus(id: .microphone, title: "Mic", detail: "", granted: false)]
        kit.model.prepare(query: "")
        #expect(kit.model.orderedQuestions.first?.id == "microphone")
        #expect(kit.model.orderedQuestions.count == kit.model.catalog.questions.count)
    }

    @Test func `the ask box sends trimmed text and ignores blanks`() throws {
        let kit = try harness()
        kit.model.prepare(query: "")
        kit.model.askAI("   ")
        #expect(kit.recorder.asked.isEmpty)
        kit.model.askAI("  no text appears \n")
        #expect(kit.recorder.asked == ["no text appears"] && kit.recorder.closes == 0)
    }

    @Test func `live state reads permissions and usage again`() throws {
        var usage: [HelpCoreAction: Int] = [:]
        let kit = try harness(coreUsage: { usage })
        kit.model.prepare(query: "")
        #expect(kit.model.usageCount(.ring) == 0)
        usage[.ring] = 2
        kit.state.permissions = [HelpPermissionStatus(id: .microphone, title: "Mic", detail: "", granted: false)]
        kit.model.refreshLiveState()
        #expect(kit.model.usageCount(.ring) == 2 && kit.model.missingPermissions.count == 1)
    }

    @Test(arguments: InterfaceStyle.allCases, HelpCoreAction.allCases)
    func `every core action draws its scene and steps`(style: InterfaceStyle, action: HelpCoreAction) async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            let kit = try harness()
            kit.model.prepare(query: "")
            kit.model.showAction(action)
            try await SettingsBehaviorTestSupport.withWindow(
                HelpWindowView(model: kit.model).environment(\.interfaceStyle, style), width: 1120, height: 740
            ) { _, host in
                let ui = SettingsBehaviorTestSupport.self
                try await ui.wait { ui.contains(action.steps[0].title, in: host) }
                for step in action.steps { #expect(ui.contains(step.title, in: host)) }
            }
        }
    }

    @Test func `the ring is practiced on the saved actions and counts as used`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            var recorded: [HelpCoreAction] = []
            let kit = try harness(recordCoreAction: { recorded.append($0) })
            let action = try #require(kit.settings.ringConfiguration.actions.first)
            kit.model.prepare(query: "")
            kit.model.showAction(.ring)
            kit.model.tryAction(.ring)
            try await SettingsBehaviorTestSupport.withWindow(
                HelpWindowView(model: kit.model), width: 1120, height: 740
            ) { _, host in
                let ui = SettingsBehaviorTestSupport.self
                try await ui.wait { ui.elements(in: host).contains { $0.label == action.title } }
                try ui.button(action.title, in: host).press()
                #expect(recorded == [.ring] && kit.recorder.closes == 0)
            }
        }
    }

    @Test func `the shortcuts page opens settings and switches windows`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            let kit = try harness()
            kit.settings.setHotkey(HelpCatalogTests.controlOptionR, for: .openHelp)
            kit.model.prepare(query: "")
            kit.model.show(.shortcuts)
            try await SettingsBehaviorTestSupport.withWindow(
                HelpWindowView(model: kit.model), width: HelpWindowView.minimumSize.width, height: 740
            ) { _, host in
                let ui = SettingsBehaviorTestSupport.self
                try await ui.wait { ui.contains(HelpPage.shortcuts.title, in: host) }
                let chat = HelpShortcutSection.chat.title
                try ui.button(chat, in: host).press()
                #expect(kit.model.shortcutContext == .section(.chat))
                let openHelp = try #require(kit.model.catalog.shortcuts(in: .global).first { $0.target == .action(.openHelp) })
                try ui.button(openHelp.title, in: host).press()
                #expect(kit.recorder.settings == [.shortcuts] && kit.recorder.closes == 0)
                try ui.button(HelpShortcutContext.commands.title, in: host).press()
                let command = try #require(kit.model.catalog.commands.first)
                try await ui.wait { ui.contains(command.title, in: host) }
            }
        }
    }

    @Test func `nothing found shows a way to ask the AI`() async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            let kit = try harness()
            kit.model.prepare(query: "zzzz no such thing")
            try await SettingsBehaviorTestSupport.withWindow(
                HelpWindowView(model: kit.model), width: 1120, height: 740
            ) { _, host in
                let ui = SettingsBehaviorTestSupport.self
                try await ui.wait { ui.contains(L("help.search.empty", "zzzz no such thing"), in: host) }
                try ui.button(L("help.search.askAI"), in: host).press()
                #expect(kit.recorder.asked == ["zzzz no such thing"])
            }
        }
    }

    @Test(arguments: [false, true])
    func `the status strip and permission banner follow what is missing`(missing: Bool) async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            let kit = try harness()
            kit.state.permissions = [HelpPermissionStatus(id: .accessibility, title: "AX", detail: "Needed",
                                                          granted: !missing)]
            kit.model.prepare(query: "")
            try await SettingsBehaviorTestSupport.withWindow(
                HelpWindowView(model: kit.model), width: 1120, height: 740
            ) { _, host in
                let ui = SettingsBehaviorTestSupport.self
                let banner = L("help.start.permission.title", "AX")
                try await ui.wait { ui.contains(HelpCoreAction.voice.tryTitle, in: host) }
                #expect(ui.contains(banner, in: host) == missing)
                kit.model.show(.faq)
                let question = try #require(kit.model.catalog.questions.first)
                try await ui.wait { ui.contains(question.question, in: host) }
                #expect(ui.elements(in: host).contains { $0.label == L("help.faq.fix") } == missing)
                if missing {
                    try ui.button(L("help.faq.fix"), in: host).press()
                    #expect(kit.recorder.fixed == [.accessibility])
                }
            }
        }
    }

    @Test(arguments: InterfaceStyle.allCases)
    func `practice replaces the scene and returns from it`(style: InterfaceStyle) async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            let kit = try harness()
            kit.model.prepare(query: "")
            try await SettingsBehaviorTestSupport.withWindow(
                HelpWindowView(model: kit.model).environment(\.interfaceStyle, style), width: 1120, height: 740
            ) { _, host in
                let ui = SettingsBehaviorTestSupport.self
                try await ui.wait { ui.contains(HelpCoreAction.voice.tryTitle, in: host) }
                try ui.button(HelpCoreAction.voice.tryTitle, in: host).press()
                try await ui.wait { ui.contains(L("help.action.practice.done"), in: host) }
                try ui.button(L("help.action.practice.done"), in: host).press()
                try await ui.wait { ui.contains(HelpCoreAction.voice.tryTitle, in: host) }
                #expect(kit.model.practicingAction == nil)
            }
        }
    }

    @Test(arguments: InterfaceStyle.allCases)
    func `the sidebar feedback menu offers and dispatches all three choices`(style: InterfaceStyle) async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            let kit = try harness()
            kit.settings.interfaceStyle = style
            let controller = HelpWindowController(settingsStore: kit.settings, model: kit.model)
            kit.model.actions.close = { [weak controller] in kit.recorder.closes += 1; controller?.dismiss() }
            controller.show(query: "")
            defer { controller.dismiss() }
            let window = try #require(controller.presentedWindow)
            let host = try #require(window.contentView)
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            try await SettingsBehaviorTestSupport.wait {
                descendants(host).contains { $0 is NSPopUpButton }
            }
            // Render the menu's actual content without AppKit's tracking loop, which
            // can terminate the SwiftPM host before it reports test completion.
            try await SettingsBehaviorTestSupport.withWindow(VStack {
                HelpFeedbackOptions(model: kit.model)
            }, width: 300, height: 180) { _, options in
                for choice in FeedbackDestination.allCases {
                    try SettingsBehaviorTestSupport.button(choice.title, in: options).press()
                    #expect(kit.recorder.feedback.last == choice)
                    #expect(controller.presentedWindow === window && kit.recorder.closes == 0)
                }
            }
            #expect(kit.recorder.feedback == FeedbackDestination.allCases && kit.recorder.urls.isEmpty)
        }
    }

    @Test func `keys map to the guide's actions`() {
        #expect(HelpWindowController.key(keyCode: 53, characters: "", command: false) == .escape)
        #expect(HelpWindowController.key(keyCode: 126, characters: "", command: false) == .up)
        #expect(HelpWindowController.key(keyCode: 125, characters: "", command: false) == .down)
        #expect(HelpWindowController.key(keyCode: 36, characters: "\r", command: false) == .enter)
        #expect(HelpWindowController.key(keyCode: 76, characters: "\r", command: true) == .commandEnter)
        #expect(HelpWindowController.key(keyCode: 3, characters: "f", command: true) == .find)
        #expect(HelpWindowController.key(keyCode: 19, characters: "2", command: true) == .page(2))
        #expect(HelpWindowController.key(keyCode: 23, characters: "5", command: true) == nil)
        #expect(HelpWindowController.key(keyCode: 3, characters: "f", command: false) == nil)
    }

    @Test func `the window has room for its two columns`() {
        #expect(HelpWindowView.defaultSize.width >= HelpWindowView.minimumSize.width)
        #expect(HelpWindowView.defaultSize.height >= HelpWindowView.minimumSize.height)
        #expect(HelpWindowView.minimumSize.width > HelpWindowView.sidebarWidth + 600)
    }

    @Test func `the guide title uses the localized usage guide name without a brand`() {
        for language in AppLanguage.allCases {
            let title = AppLocalization.shared.string("help.title", in: language)
            #expect(title == AppLocalization.shared.string("ask.plugin.help.title", in: language))
            #expect(!title.localizedCaseInsensitiveContains("Typeflux"))
        }
        #expect(AppLocalization.shared.string("help.title", in: .simplifiedChinese) == "使用指南")
    }

    @Test func `examples suit what the keyword takes`() throws {
        let catalog = HelpCatalog.build(HelpCatalogTests.input())
        let translate = try #require(catalog.keywords.first { $0.keyword == HelpCatalogTests.translate })
        #expect(HelpKeywordDetail.examples(translate) == ["fy " + L("help.keyword.example.translate"), "fy"])
        let lock = try #require(catalog.keywords.first { $0.keyword == HelpCatalogTests.lock })
        #expect(HelpKeywordDetail.examples(lock) == ["lockscreen"])
        let files = try #require(catalog.keywords.first { $0.keyword == HelpCatalogTests.files })
        #expect(HelpKeywordDetail.examples(files) == ["f " + L("help.keyword.example.search")])
    }

    static func snapshotURL(_ directory: String, style: InterfaceStyle, dark: Bool, name: String) -> URL {
        let file = "\(style.rawValue)-\(dark ? "dark" : "light")-\(name).png"
        return URL(fileURLWithPath: directory).appendingPathComponent(file)
    }

}
