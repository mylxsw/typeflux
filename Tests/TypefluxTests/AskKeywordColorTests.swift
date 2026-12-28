import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct AskKeywordColorTests {
    @Test(arguments: [AskKillAppPlugin.id, AskSystemCommand.shutdown.id, AskSettingsPlugin.id])
    func `custom aliases resolve to the configured plugin`(pluginID: String) throws {
        let plugins: [any AskLauncherPlugin] = [AskKillAppPlugin(), AskSystemCommandPlugin(command: .shutdown),
                                                AskSettingsPlugin()]
        let keyword = AskKeyword(keyword: "custom", pluginID: pluginID, aliases: ["alias"])
        let session = AskPluginSession(plugins: plugins, keywords: { [keyword] })
        defer { session.deactivate() }
        #expect(session.detect(in: "ALIAS ") == "")
        #expect(session.keyword == keyword)
        let plugin = try #require(session.plugin)
        #expect(plugin.id == pluginID)
    }


}
