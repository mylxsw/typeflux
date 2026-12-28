import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("World clock in the real launcher", .serialized, .exclusiveUIState)
@MainActor
struct WorldClockLauncherIntegrationTests {
    private static func prepare(_ model: AskConversationModel) {
        model.worldClock = WorldClockLauncherModel(directory: WorldClockFixtures.directory,
                                                   clock: { WorldClockFixtures.now },
                                                   localZone: { WorldClockFixtures.shanghai })
    }

    @Test func `keyword registration and settings`() {
        #expect(AskPluginRegistry.pluginIDs.contains(AskWorldClockPlugin.id))
        let defaults = AskPluginRegistry.defaultKeywords.filter { $0.pluginID == AskWorldClockPlugin.id }
        #expect(defaults.map(\.allKeywords) == [["tz", "时间", "时区", "世界时钟", "worldclock"]])
        #expect(AskKeywordMatcher.match("tz 伦敦", keywords: defaults) == .active(defaults[0], argument: "伦敦"))
        let known = AskPluginRegistry.coveredGroups.filter { $0 != AskWorldClockPlugin.id }
        let migrated = AskPluginRegistry.keywords(saved: [AskKeyword(keyword: "cal", pluginID: AskCalendarPlugin.id)],
                                                  known: known)
        #expect(migrated.contains { $0.pluginID == AskWorldClockPlugin.id && $0.keyword == "tz" })
        #expect(AskKeywordKind(pluginID: AskWorldClockPlugin.id) == .worldClock)
        #expect(AskKeywordKind.worldClock.pluginID == AskWorldClockPlugin.id)
        #expect(AskKeywordKind.worldClock.symbol == "globe" && !AskKeywordKind.worldClock.title.isEmpty)
        #expect(AskKeywordSection.typeflux.kinds.contains(.worldClock))
        let draft = AskKeywordDraft(editing: .init(keyword: "tz", pluginID: AskWorldClockPlugin.id,
                                                   options: [WorldClockPreferences.stepOption: "15", "custom": "kept"]))
        #expect(draft.kind == .worldClock && draft.fieldProblem == nil && draft.titlePlaceholder.isEmpty)
        #expect(draft.result().options == [WorldClockPreferences.stepOption: "15", "custom": "kept"])
        #expect(!draft.displayName.isEmpty)
        #expect(!AskKeywordListPresentation.name(of: defaults[0]).isEmpty)
        #expect(!AskKeywordListPresentation.summary(of: defaults[0], interface: .english, secondLanguage: "en").isEmpty)
    }

    @Test func `plugin runs locally without selected text`() async throws {
        let plugin = AskWorldClockPlugin()
        #expect(plugin.entersOnReturn && plugin.runsWithoutInput && !plugin.usesSelectionInput)
        #expect(plugin.defaultKeywords == AskWorldClockPlugin.keywords && plugin.symbol == "globe")
        #expect(plugin.keywordColor == AskTheme.accent && !plugin.title.isEmpty)
        #expect(!plugin.placeholder(selectionLines: 2).isEmpty)
        #expect(plugin.chipDetail(for: plugin.defaultKeywords[0], language: .english) == nil)
        let request = AskPluginRequest(text: "伦敦", origin: .argument, keyword: plugin.defaultKeywords[0], options: [:],
                                       interfaceLanguage: .english)
        let plan = await plugin.plan(request)
        #expect(plan.mode == .live && plan.debounce == .zero)
        #expect(try await plugin.run(request, plan: plan, progress: { _ in }).body == "伦敦")
        var selection = request
        selection.origin = .selection
        #expect(try await plugin.run(selection, plan: plan, progress: { _ in }).body.isEmpty)
        #expect(plugin.nextOptions(after: plan, request: request, step: 1) == nil)
    }
}

@Suite("World clock visuals", .serialized, .exclusiveUIState)
@MainActor
struct WorldClockLauncherVisualTests {

}
