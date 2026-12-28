import Foundation
@testable import Typeflux
import XCTest

@MainActor
final class SettingsPolishTests: XCTestCase {
    private var suite: String!
    private var root: URL!
    private var settings: SettingsStore!

    override func setUp() {
        suite = "settings-polish-" + UUID().uuidString
        root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        settings = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
    }

    override func tearDown() {
        settings.defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func viewModel() -> StudioViewModel {
        StudioViewModel(
            settingsStore: settings,
            historyStore: SQLiteHistoryStore(baseDir: root),
            initialSection: .agent,
            modelLibrary: AskModelLibrary(defaults: settings.defaults, automaticallyLoadsCatalog: false)
        )
    }

    func testClosingOrEditingMCPDraftCancelsItsTestAndClearsStaleResults() async {
        let model = viewModel()
        model.beginAddMCPServer()
        model.mcpDraftTransportType = .http
        model.mcpDraftHTTPURL = ""
        model.testMCPDraftConnection()
        XCTAssertEqual(model.mcpConnectionTestState, .testing)
        model.resetMCPDraftConnectionTest()
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        XCTAssertEqual(model.mcpConnectionTestState, .idle)
        model.mcpConnectionTestState = .failure(message: "Old endpoint")
        model.resetMCPDraftConnectionTest()
        XCTAssertEqual(model.mcpConnectionTestState, .idle)
    }

    func testClosingDraftDoesNotClearSavedServerConnectionResult() async {
        let model = viewModel()
        let server = MCPServerConfig(name: "Invalid fixture", transport: .http(.init(url: "")))
        model.importMCPServers([server])
        model.testMCPConnection(for: server)
        model.beginAddMCPServer()
        model.resetMCPDraftConnectionTest()
        XCTAssertEqual(model.mcpServerTestResults[server.id], .testing)
        for _ in 0 ..< 100 where model.mcpServerTestResults[server.id] == .testing {
            await Task.yield()
        }
        guard case .failure? = model.mcpServerTestResults[server.id]
        else { return XCTFail("Expected fixture validation failure") }
        XCTAssertEqual(model.mcpConnectionTestState, .idle)
    }



    func testConfigurationLabelsAreLocalizedAndMCPStillShowsConnectionResults() {
        let previousLanguage = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(previousLanguage) }
        for language in AppLanguage.allCases {
            AppLocalization.shared.setLanguage(language)
            XCTAssertNotEqual(L("models.configured"), "models.configured")
            XCTAssertNotEqual(L("imagegen.unsaved"), "imagegen.unsaved")
            XCTAssertNotEqual(L("agent.mcp.kv.key"), "agent.mcp.kv.key")
            XCTAssertEqual(MCPServerStatusPresentation(enabled: true, result: .success(tools: [])).state, .connected)
        }
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        XCTAssertEqual(L("models.configured"), "已配置")
    }
}
