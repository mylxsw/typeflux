import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Typeflux

@Suite("System monitor keyword", .serialized, .exclusiveUIState)
@MainActor
struct AskSystemMonitorPluginTests {
    typealias F = SystemMonitorFixtures

    private func request(_ text: String, origin: AskPluginRequest.Origin = .argument) -> AskPluginRequest {
        AskPluginRequest(text: text, origin: origin, keyword: AskSystemMonitorPlugin.keywords[0], options: [:],
                         interfaceLanguage: .english)
    }

    @Test func keywordsAndRegistration() {
        withSystemMonitorLanguage {
            #expect(AskSystemMonitorPlugin.keywords.map(\.keyword) == ["top", "监控"])
            #expect(AskPluginRegistry.pluginIDs.contains(AskSystemMonitorPlugin.id))
            let defaults = AskPluginRegistry.defaultKeywords.filter { $0.pluginID == AskSystemMonitorPlugin.id }
            // `top` and `监控` do the same thing: one entry, with the English name as another alias.
            #expect(defaults.map(\.allKeywords) == [["top", "监控", "systemmonitor"]])
            #expect(AskKeywordAliases.englishName(for: AskSystemMonitorPlugin.keywords[0]) == "systemmonitor")
            let plugin = AskSystemMonitorPlugin()
            #expect(plugin.runsWithoutInput && !plugin.usesSelectionInput && plugin.entersOnReturn)
            #expect(plugin.title == "System Monitor" && plugin.symbol == "gauge.medium")
            #expect(plugin.placeholder(selectionLines: 3) == "Filter processes by name or PID")
            #expect(plugin.chipDetail(for: AskSystemMonitorPlugin.keywords[0], language: .english) == nil)
            #expect(plugin.optionName == nil)
            #expect(plugin.defaultKeywords == AskSystemMonitorPlugin.keywords)
        }
    }

    @Test func savedKeywordListsGainTheMonitor() {
        let saved = [AskKeyword(keyword: "fy", pluginID: AskTranslatePlugin.id)]
        let known = AskPluginRegistry.coveredGroups.filter { $0 != AskSystemMonitorPlugin.id }
        let keywords = AskPluginRegistry.keywords(saved: saved, known: known)
        #expect(keywords.contains { $0.pluginID == AskSystemMonitorPlugin.id && $0.contains("top") })
        if case let .hint(found)? = AskKeywordMatcher.match("top", keywords: keywords) {
            #expect(found.pluginID == AskSystemMonitorPlugin.id)
        } else {
            Issue.record("`top` should offer the monitor")
        }
    }

    @Test func runsLiveAndCarriesTheFilter() async throws {
        let plugin = AskSystemMonitorPlugin()
        let plan = await plugin.plan(request("chrome"))
        #expect(plan.mode == .live && plan.debounce == .zero)
        let output = try await plugin.run(request("chrome"), plan: plan, progress: { _ in })
        #expect(output.body == "chrome" && output.items.isEmpty)
        let selection = try await plugin.run(request("selected words", origin: .selection), plan: plan, progress: { _ in })
        #expect(selection.body.isEmpty)
        #expect(plugin.nextOptions(after: plan, request: request(""), step: 1) == nil)
    }

    @Test func openingFromTheWindowEntersTheKeywordFocused() throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let model = fixture.model
        model.launcherDraft.text = "leftover"
        model.openSystemMonitorInLauncher(focus: .memory)
        #expect(model.showsSystemMonitor)
        #expect(model.launcherDraft.text.isEmpty)
        #expect(model.systemMonitor.focus == .memory && model.systemMonitor.sort == .memory)
        // Again while it shows: only the focus changes.
        model.openSystemMonitorInLauncher(focus: nil)
        #expect(model.showsSystemMonitor && model.systemMonitor.focus == nil)

        var shown = 0
        model.onShowLauncher = { then in shown += 1; then() }
        model.openSystemMonitorInLauncher(focus: .cpu)
        #expect(shown == 1 && model.systemMonitor.focus == .cpu)
    }

    @Test func effectsDoWhatTheKeysAsk() throws {
        try withSystemMonitorLanguage {
            let fixture = try AskTestFixture()
            defer { fixture.model.resetSession() }
            let model = fixture.model
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("system.monitor.\(UUID().uuidString)"))
            let previous = AskQuickResults.pasteboard
            AskQuickResults.pasteboard = pasteboard
            defer { AskQuickResults.pasteboard = previous; pasteboard.releaseGlobally() }

            let gone = F.systemProcess(Int32.max - 7, "vanished", cpu: 0)
            #expect(model.performSystemMonitorEffect(.handled) == .stay)
            #expect(model.performSystemMonitorEffect(.unhandled) == .stay)
            #expect(model.performSystemMonitorEffect(.activate(gone)) == .stay)
            #expect(model.commandFeedback == "“vanished” is no longer running.")
            #expect(model.performSystemMonitorEffect(.copy("912")) == .stay)
            #expect(pasteboard.string(forType: .string) == "912")
            #expect(model.performSystemMonitorEffect(.terminated(gone, success: true)) == .stay)
            #expect(model.commandFeedback == "Quit “vanished”.")
            _ = model.performSystemMonitorEffect(.terminated(gone, success: false))
            #expect(model.commandFeedback == "Couldn’t quit “vanished”.")
            _ = model.performSystemMonitorEffect(.refused(gone, .system))
            #expect(model.commandFeedback == "“vanished” is a system process and can’t be quit here.")
            _ = model.performSystemMonitorEffect(.refused(gone, .typeflux))
            #expect(model.commandFeedback == "Typeflux can’t quit itself here.")

        }
    }

    @Test func footerNamesTheKeys() {
        withSystemMonitorLanguage {
            let monitor = SystemMonitorLauncherModel()
            let rows = F.processes
            #expect(SystemMonitorLauncherView.hint(model: monitor, rows: rows, windowOpen: false)
                == "↑↓ Choose · ⇥ Cards · ⌘O Own window · esc Back")
            #expect(SystemMonitorLauncherView.hint(model: monitor, rows: rows, windowOpen: true)
                == "↑↓ Choose · ⇥ Cards · ⌘O Go to window · esc Back")
            monitor.select(912)
            #expect(SystemMonitorLauncherView.hint(model: monitor, rows: rows, windowOpen: false)
                == "↩ Switch · ⌘C Copy PID · ⌘⌫ Quit (⌥ to force) · ⌘O Own window")
            monitor.terminator = SystemProcessTerminator(currentUID: 501, ownPID: 1)
            _ = monitor.handle(.terminate(force: false), rows: rows)
            #expect(SystemMonitorLauncherView.hint(model: monitor, rows: rows, windowOpen: false) == "↩ Quit · esc Cancel")
            monitor.cancelConfirmation()
            _ = monitor.handle(.terminate(force: true), rows: rows)
            #expect(SystemMonitorLauncherView.hint(model: monitor, rows: rows, windowOpen: false)
                == "↩ Force quit · esc Cancel")
        }
    }

}

@Suite("System monitor window", .serialized, .exclusiveUIState)
@MainActor
struct SystemMonitorWindowControllerTests {
    typealias F = SystemMonitorFixtures

    @Test func windowRowsOpenTheLauncher() throws {
        let defaults = try #require(UserDefaults(suiteName: "system-monitor-window-" + UUID().uuidString))
        let store = SystemMonitorStore(sampler: FakeSystemMetricsSampler(), runningApps: { [] })
        let controller = SystemMonitorWindowController(defaults: defaults, store: store)
        var opened: [SystemMonitorMetric?] = []
        controller.openInLauncher = { opened.append($0) }
        controller.openInLauncher(.disk)
        #expect(opened == [.disk])
    }
}

@MainActor
func withSystemMonitorLanguageAsync(_ language: AppLanguage = .english, _ body: () async throws -> Void) async rethrows {
    let original = AppLocalization.shared.language
    AppLocalization.shared.setLanguage(language)
    defer { AppLocalization.shared.setLanguage(original) }
    try await body()
}
