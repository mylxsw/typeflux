import AppKit
import SwiftUI
import Testing
@testable import Typeflux

extension TerminalCommandTests {
    @Test func `outside dismissal waits for consent but explicit cancellation stays available`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        dispatcher.pauseAuthorization = true
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model)
        #expect(model.allowsLauncherOutsideDismissal)
        model.submitTerminalCommand(request) { Issue.record("Cancelled command completed") }
        #expect(!model.allowsLauncherOutsideDismissal)
        try await AskQuickSearchSessionTests.wait { dispatcher.authorization != nil }
        model.foldLauncherKeyword()
        #expect(model.allowsLauncherOutsideDismissal)
        dispatcher.authorization?.resume(); dispatcher.authorization = nil
        try await AskQuickSearchSessionTests.wait { !model.terminalCommandSending }
        #expect(dispatcher.requests.isEmpty)
        model.recordingIsActive = { true }
        #expect(!model.allowsLauncherOutsideDismissal)
        model.recordingIsActive = { false }
    }

    @Test func `cancelling before the dispatch task starts never requests permission`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model)
        model.submitTerminalCommand(request) { Issue.record("Cancelled command completed") }
        model.foldLauncherKeyword()
        try await AskQuickSearchSessionTests.wait { !model.terminalCommandSending }
        #expect(dispatcher.authorizations.isEmpty && dispatcher.requests.isEmpty)
    }

    @Test func riskyInitialSubmissionRequiresExplicitConfirmationAndRejectsStaleInput() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model, command: "git push --force")
        var completed = 0
        model.submitTerminalCommand(request) { completed += 1 }
        #expect(model.pendingTerminalRisk?.risk == .forcePush && dispatcher.authorizations.isEmpty)
        #expect(model.cancelTerminalRisk() && !model.cancelTerminalRisk())
        model.confirmTerminalRisk { completed += 1 }
        #expect(dispatcher.requests.isEmpty && completed == 0)
        model.submitTerminalCommand(request) { completed += 1 }
        model.launcherDraft.text = "git status"
        model.confirmTerminalRisk { completed += 1 }
        #expect(dispatcher.authorizations.isEmpty && completed == 0)
        model.launcherDraft.text = request.command
        model.submitTerminalCommand(request) { completed += 1 }
        model.confirmTerminalRisk { completed += 1 }
        model.confirmTerminalRisk { completed += 1 }
        try await AskQuickSearchSessionTests.wait { completed == 1 }
        #expect(dispatcher.requests == [request] && model.pendingTerminalRisk == nil)
    }

    @Test func `dispatch uses the snapshot and prevents duplicates`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        dispatcher.pauseSend = true
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model, command: "  printf '%s' \"a b\"  ", terminal: .iterm)
        var completed = 0
        model.submitTerminalCommand(request) { completed += 1 }
        model.submitTerminalCommand(request) { completed += 1 }
        try await AskQuickSearchSessionTests.wait { dispatcher.sending != nil }
        #expect(dispatcher.authorizations == [.iterm] && dispatcher.requests == [request])
        dispatcher.sending?.resume(); dispatcher.sending = nil
        try await AskQuickSearchSessionTests.wait { !model.terminalCommandSending }
        #expect(completed == 1 && !model.plugins.isActive)
        #expect(model.launcherInputHistory.history.entries.isEmpty)
    }

    @Test func `stale or forged actions and programmatic actions do not dispatch`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model)
        #expect(model.performPluginAction(.init(kind: .terminalCommand(request), title: "", symbol: "")) == .stay)
        model.submitTerminalCommand(.init(command: "different", terminal: .terminal)) {}
        model.submitTerminalCommand(.init(command: "pwd", terminal: .iterm)) {}
        model.launcherDraft.text = "changed"
        model.submitTerminalCommand(request) {}
        #expect(dispatcher.authorizations.isEmpty && dispatcher.requests.isEmpty)
    }

    @Test(arguments: [true, false]) func `consent cannot execute stale input`(changePresentation: Bool) async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        dispatcher.pauseAuthorization = true
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model)
        model.submitTerminalCommand(request) { Issue.record("Stale dispatch completed") }
        try await AskQuickSearchSessionTests.wait { dispatcher.authorization != nil }
        if changePresentation {
            model.launcherPresentationID = UUID()
        } else {
            model.launcherDraft.text = "changed"
        }
        dispatcher.authorization?.resume(); dispatcher.authorization = nil
        try await AskQuickSearchSessionTests.wait { !model.terminalCommandSending }
        #expect(dispatcher.requests.isEmpty)
    }

    @Test func `permission failure keeps input and does not replay`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        dispatcher.authorizationError = .permissionDenied
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model)
        model.submitTerminalCommand(request) { Issue.record("Denied dispatch completed") }
        try await AskQuickSearchSessionTests.wait { !model.terminalCommandSending }
        #expect(dispatcher.requests.isEmpty && model.launcherDraft.text == "pwd")
        #expect(model.commandFeedback == TerminalCommandError.permissionDenied.localizedDescription)
        #expect(model.plugins.plan?.action(for: .optionEnter)?.kind == .terminalCommand(request))
    }

    @Test func `disabled keyword during consent does not dispatch`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        dispatcher.pauseAuthorization = true
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model)
        model.submitTerminalCommand(request) { Issue.record("Disabled keyword completed") }
        try await AskQuickSearchSessionTests.wait { dispatcher.authorization != nil }
        var keyword = AskTerminalCommandPlugin.keywords[0]
        keyword.enabled = false
        model.modelLibrary.settings.saveAskLauncherKeywords([keyword])
        dispatcher.authorization?.resume(); dispatcher.authorization = nil
        try await AskQuickSearchSessionTests.wait { !model.terminalCommandSending }
        #expect(dispatcher.requests.isEmpty)
    }

    @Test func `cancelled consent failure does not present an obsolete alert`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        dispatcher.pauseAuthorization = true
        dispatcher.authorizationError = .permissionDenied
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model)
        model.submitTerminalCommand(request) { Issue.record("Cancelled consent completed") }
        try await AskQuickSearchSessionTests.wait { dispatcher.authorization != nil }
        model.foldLauncherKeyword()
        dispatcher.authorization?.resume(); dispatcher.authorization = nil
        try await AskQuickSearchSessionTests.wait { !model.terminalCommandSending }
        #expect(dispatcher.requests.isEmpty && model.launcherDraft.text.isEmpty)
    }

    @Test func `uncertain receipt does not replay or report completion`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        dispatcher.sendError = .uncertain
        model.terminalCommandDispatcher = dispatcher
        let request = try await prepare(model)
        model.submitTerminalCommand(request) { Issue.record("Uncertain dispatch completed") }
        try await AskQuickSearchSessionTests.wait { !model.terminalCommandSending }
        #expect(dispatcher.requests == [request] && model.launcherDraft.text == "pwd")
        #expect(model.commandFeedback == TerminalCommandError.uncertain.localizedDescription)
    }

    @Test func `command never becomes history or an AI request`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        _ = try await prepare(model, command: "echo private")
        model.recordLauncherInput(destination: .keyword)
        model.recordAbandonedLauncherInput()
        model.askAIFromPlugin()
        model.submitLauncher()
        #expect(model.launcherInputHistory.history.entries.isEmpty)
        #expect(await fixture.api.sends.isEmpty)
        model.foldLauncherKeyword()
        #expect(model.launcherDraft.text.isEmpty)
        for text in ["cmd echo private", "> echo private"] {
            model.launcherDraft.text = text
            model.recordAbandonedLauncherInput()
            model.submitLauncher()
            #expect(model.launcherInputHistory.history.entries.isEmpty)
            #expect(await fixture.api.sends.isEmpty)
            model.launcherDismissedAt = Date()
            _ = model.resetLauncherForPresentation()
            #expect(model.launcherDraft.text.isEmpty)
        }
    }

    @Test func `workflow and keyword hotkey only prepare the mode`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        model.terminalCommandDispatcher = dispatcher
        #expect(model.runLauncherKeyword("cmd", argument: "pwd", chain: ["workflow"]))
        try await AskQuickSearchSessionTests.wait { model.plugins.isPlanCurrent }
        #expect(dispatcher.requests.isEmpty && !model.plugins.isRunning)
        model.enterKeywordShortcut(.init(binding: .defaultAuxiliary, keyword: "cmd",
                                         pluginID: AskTerminalCommandPlugin.id), refreshingWorkflows: false)
        #expect(model.isTerminalCommandMode && model.launcherDraft.text.isEmpty)
        #expect(dispatcher.requests.isEmpty)
    }

    @Test func `moving the launcher terminal keeps its running PTY and output`() throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        let process = FakeTerminalProcess()
        let center = TerminalSessionCenter(
            history: TerminalCommandHistory(defaults: UserDefaults(suiteName: UUID().uuidString)!),
            makeProcess: { process }
        )
        model.terminalSessionCenter = center
        let window = TerminalSessionWindowController()
        model.terminalSessionWindow = window
        defer {
            window.moveBack()
            center.terminateAll()
            model.resetSession()
        }
        model.launchTerminal(command: "printf output", settings: .init())
        let session = try #require(model.launcherTerminal?.session)
        process.emit("\u{1b}]133;B\u{7}\u{1b}]133;C\u{7}output")
        let block = session.runningBlock?.id
        var dismissed = false
        model.moveLauncherTerminal { dismissed = true }
        #expect(dismissed && model.launcherTerminal == nil && model.terminalHomeSessions.first === session)
        #expect(window.selected === session && session.host == .window(window.windowID))
        #expect(center.sessions.first === session)
        #expect(session.runningBlock?.id == block && process.started.count == 1 && process.terminations == 0)
        process.emit("\r\n\u{1b}]133;D;0\u{7}")
        #expect(session.blocks.last?.output.string == "output")
        window.moveBack()
        #expect(model.launcherTerminal?.session === session && session.host == .launcher)
    }

    @Test func `built-in submission validates the snapshot and needs no consent`() async throws {
        let fixture = try AskTestFixture()
        let model = fixture.model
        defer { model.resetSession() }
        let dispatcher = TestTerminalDispatcher()
        let runner = TestTerminalRunner()
        model.terminalCommandDispatcher = dispatcher
        model.terminalRunnerOverride = runner
        _ = try await prepare(model, command: "ls -la", terminal: .iterm)
        let builtin = TerminalCommandRequest(command: "ls -la", terminal: .iterm, builtin: TerminalRunSettings())
        var forged = builtin
        forged.builtin = TerminalRunSettings(directory: "/etc")
        model.submitTerminalCommand(forged) { Issue.record("Forged settings ran") }
        #expect(runner.requests.isEmpty)
        var completed = 0
        model.submitTerminalCommand(builtin) { completed += 1 }
        #expect(runner.requests == [builtin] && completed == 1)
        #expect(dispatcher.authorizations.isEmpty && !model.terminalCommandSending && !model.plugins.isActive)
        let services = try #require(runner.services.first)
        #expect((services.dispatcher as? TestTerminalDispatcher) === dispatcher)
        model.submitTerminalCommand(builtin) { completed += 1 }
        #expect(runner.requests.count == 1 && completed == 1)
    }

}
