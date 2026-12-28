import AppKit
import Combine
import SwiftUI
@testable import Typeflux
import XCTest

/// The redesigned Agent settings page: view helpers, MCP actions and rendering of every pane.
@MainActor
final class AgentSettingsRedesignTests: XCTestCase {
    private var root: URL!
    private var suite: String!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-settings-\(UUID().uuidString)")
        suite = "agent-settings-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func settings() throws -> SettingsStore {
        SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    func testSkillFilteringAndInstallPreview() {
        let skills = [AskSkill(name: "email-reply", description: "Reply to mail", body: ""),
                      AskSkill(name: "data-analysis", description: "Analyse tables", body: "")]
        let filter = AskToolsSettingsView.filteredSkills
        XCTAssertEqual(filter(skills, [], "", .all).map(\.name), ["email-reply", "data-analysis"])
        XCTAssertEqual(filter(skills, [], "MAIL", .all).map(\.name), ["email-reply"])
        XCTAssertEqual(filter(skills, [], "tables", .all).map(\.name), ["data-analysis"])
        XCTAssertEqual(filter(skills, ["email-reply"], "", .enabled).map(\.name), ["data-analysis"])
        XCTAssertEqual(filter(skills, ["email-reply"], " ", .disabled).map(\.name), ["email-reply"])

        XCTAssertNil(AskToolsSettingsView.installPreview("  "))
        let invalid = AskToolsSettingsView.installPreview("https://example.com/a/b")
        XCTAssertEqual(invalid?.valid, false)
        let folder = AskToolsSettingsView.installPreview("https://github.com/acme/skills/tree/main/skills/pdf")
        XCTAssertEqual(folder?.valid, true)
        XCTAssertEqual(folder?.text, L("agent.skills.install.preview", "acme/skills", "main", "skills/pdf"))
        let repository = AskToolsSettingsView.installPreview("github.com/acme/skills")
        XCTAssertEqual(repository?.text, L("agent.skills.install.preview", "acme/skills",
                                           L("agent.skills.install.defaultBranch"), L("agent.skills.install.root")))
    }

    func testFolderRemovalCanBeRestored() {
        let removed = AskToolsSettingsView.RemovedFolder(path: "/b", index: 1)
        XCTAssertEqual(AskToolsSettingsView.restoring(removed, in: ["/a", "/c"]), ["/a", "/b", "/c"])
        XCTAssertEqual(AskToolsSettingsView.restoring(removed, in: []), ["/b"])
        XCTAssertEqual(AskToolsSettingsView.restoring(removed, in: ["/b", "/a"]), ["/b", "/a"], "Already back")
    }

    func testSearchConnectionTestReportsOutcome() async {
        let config = AskSearchConfiguration(provider: .brave, apiKey: "key")
        let success = AskCloudflareConnectionTest { _ in }
        XCTAssertNil(success.succeeded)
        success.start(config)
        await waitForSearchOutcome(success)
        XCTAssertEqual(success.succeeded, true)
        success.reset()
        XCTAssertNil(success.succeeded)
        let failure = AskCloudflareConnectionTest { _ in throw AskLocalError.message("nope") }
        failure.start(config)
        await waitForSearchOutcome(failure)
        XCTAssertEqual(failure.succeeded, false)
        failure.reset()
        failure.start(.init(provider: .brave))
        XCTAssertEqual(failure.succeeded, false, "An incomplete configuration fails without searching")
    }

    private func waitForSearchOutcome(_ connection: AskCloudflareConnectionTest) async {
        let outcome = expectation(description: "Search connection publishes its outcome")
        let observation = connection.$succeeded.compactMap { $0 }.first().sink { _ in outcome.fulfill() }
        defer { observation.cancel() }
        await fulfillment(of: [outcome], timeout: 2)
    }

    func testMCPImportDuplicateAndRemoval() throws {
        let settings = try settings()
        let viewModel = StudioViewModel(settingsStore: settings, historyStore: SQLiteHistoryStore(baseDir: root.appendingPathComponent("history")),
                                        initialSection: .agent)
        viewModel.importMCPServers([])
        XCTAssertTrue(viewModel.mcpServers.isEmpty)
        let imported = try MCPServerImport.parse(#"{"mcpServers": {"notion": {"command": "npx"}}}"#)
        viewModel.importMCPServers(imported.servers)
        XCTAssertEqual(settings.mcpServers.map(\.name), ["notion"])

        let source = try XCTUnwrap(viewModel.mcpServers.first)
        let copy = try XCTUnwrap(viewModel.duplicateMCPServer(id: source.id))
        XCTAssertEqual(copy.name, L("agent.mcp.copyName", "notion"))
        XCTAssertNotEqual(copy.id, source.id)
        XCTAssertNotNil(viewModel.duplicateMCPServer(id: source.id), "A second copy gets a free name")
        XCTAssertEqual(Set(settings.mcpServers.map(\.name)).count, 3)
        XCTAssertNil(viewModel.duplicateMCPServer(id: UUID()))

        viewModel.removeMCPServer(id: copy.id)
        XCTAssertNil(viewModel.mcpServerTestResults[copy.id])
        XCTAssertEqual(settings.mcpServers.count, 2)
    }

    func testMCPConnectionResultIsRecordedPerServer() async throws {
        let settings = try settings()
        let viewModel = StudioViewModel(settingsStore: settings, historyStore: SQLiteHistoryStore(baseDir: root.appendingPathComponent("history")),
                                        initialSection: .agent)
        viewModel.importMCPServers([MCPServerConfig(name: "bad", transport: .http(.init(url: "")))])
        let server = try XCTUnwrap(viewModel.mcpServers.first)
        viewModel.testMCPConnection(for: server)
        XCTAssertEqual(viewModel.mcpServerTestResults[server.id], MCPConnectionTestState.testing)
        for _ in 0 ..< 200 where viewModel.mcpServerTestResults[server.id] == MCPConnectionTestState.testing {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .failure? = viewModel.mcpServerTestResults[server.id] else {
            return XCTFail("Expected a failed test, got \(String(describing: viewModel.mcpServerTestResults[server.id]))")
        }
        viewModel.beginEditMCPServer(server)
        viewModel.mcpDraftHTTPURL = "https://example.invalid/mcp"
        viewModel.saveMCPDraft()
        XCTAssertNil(viewModel.mcpServerTestResults[server.id], "Editing clears the stale result")
    }

    func testSearchSwitchPicksTheProviderMostLikelySetUp() {
        XCTAssertEqual(AskToolsSettingsView.providerWhenEnabling(cloudflare: .init()), .tavily)
        XCTAssertEqual(AskToolsSettingsView.providerWhenEnabling(cloudflare: .init(accountID: "  ")), .tavily)
        XCTAssertEqual(AskToolsSettingsView.providerWhenEnabling(cloudflare: .init(accountID: String(repeating: "a", count: 32))),
                       .cloudflare)

    }

    func testLauncherSwitchesPersist() throws {
        let settings = try settings()
        settings.askQuickCalculatorEnabled = false
        settings.askQuickCalculatorEnabled = true
        settings.askQuickAppSearchEnabled = false
        XCTAssertTrue(settings.askQuickCalculatorEnabled)
        XCTAssertFalse(settings.askQuickAppSearchEnabled)
    }

    func testAgentStringsExistInEveryLanguage() throws {
        var tables: [AppLanguage: [String: String]] = [:]
        for language in AppLanguage.allCases {
            let path = try XCTUnwrap(language.bundleLocalizationCandidates.compactMap {
                Bundle.module.path(forResource: $0, ofType: "lproj")
            }.first)
            let url = URL(fileURLWithPath: path).appendingPathComponent("Localizable.strings")
            tables[language] = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        }
        let english = try XCTUnwrap(tables[.english])
        let keys = english.keys.filter { $0.hasPrefix("agent.") || $0.hasPrefix("launcher.") || $0.hasSuffix(".launcher") }
            + ["common.done"]
        XCTAssertGreaterThan(keys.count, 100)
        for (language, table) in tables {
            for key in keys {
                let value = try XCTUnwrap(table[key], "\(key) is missing in \(language.rawValue)")
                XCTAssertFalse(value.isEmpty, key)
                // Every translation must take the same format arguments as English.
                for specifier in ["%d", "%@", "%1$d", "%2$d", "%1$@", "%2$@", "%3$@"] {
                    XCTAssertEqual(value.components(separatedBy: specifier).count,
                                   english[key]!.components(separatedBy: specifier).count,
                                   "\(key) \(specifier) in \(language.rawValue)")
                }
            }
        }
    }

}
