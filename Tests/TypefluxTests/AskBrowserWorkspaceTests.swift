@testable import Typeflux
import WebKit
import XCTest

@MainActor
final class AskBrowserWorkspaceTests: XCTestCase {
    private func makeWorkspace() -> AskBrowserWorkspace {
        let name = "AskBrowserWorkspaceTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return AskBrowserWorkspace(policy: AskBrowserSitePolicy(defaults: defaults), dataStore: .nonPersistent())
    }

    func testPersistentProfileIsSeparateFromTheDefaultStore() {
        let store = AskBrowserWorkspace.persistentStore()
        XCTAssertTrue(store.isPersistent)
        if #available(macOS 14.0, *) {
            XCTAssertEqual(store.identifier, AskBrowserWorkspace.profileIdentifier)
        }
    }

    func testSitesMergePermissionsAndStoredData() async throws {
        let workspace = makeWorkspace()
        workspace.policy.set(.read, for: "https://www.example.com")
        var sites = await workspace.sites()
        XCTAssertEqual(sites.map(\.host), ["https://www.example.com"])
        XCTAssertEqual(sites.first?.permission, .read)
        XCTAssertEqual(sites.first?.hasData, false)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "fixture.invalid", .path: "/", .name: "session",
                                                             .value: "1", .secure: "TRUE",
                                                             .expires: Date().addingTimeInterval(3600)]))
        await workspace.dataStore.httpCookieStore.setCookie(cookie)
        sites = await workspace.sites()
        XCTAssertEqual(sites.first { $0.host == "fixture.invalid" }?.hasData, true)
        XCTAssertEqual(sites.first { $0.host == "fixture.invalid" }?.permission, .ask)
        XCTAssertEqual(sites.first { $0.host == "fixture.invalid" }?.isOrigin, false)
        workspace.policy.set(.act, for: "fixture.invalid")
        XCTAssertEqual(workspace.policy.permission(for: "https://fixture.invalid"), .ask)
        await workspace.clearData(for: "fixture.invalid")
        sites = await workspace.sites()
        XCTAssertNil(sites.first { $0.host == "fixture.invalid" })
        await workspace.dataStore.httpCookieStore.setCookie(cookie)
        await workspace.clearAllData()
        let cookies = await workspace.dataStore.httpCookieStore.allCookies()
        XCTAssertTrue(cookies.isEmpty)
        await workspace.clearData(for: "nothing.invalid") // No records: no effect.
    }

    // MARK: - AskLocalTools integration

    func testLocalToolsOfferTheToolOnlyWithABrowser() async throws {
        let tools = AskLocalTools(registry: MCPRegistry())
        var names = await tools.definitions(conversationId: nil).map(\.name)
        XCTAssertFalse(names.contains("web_browser"))
        XCTAssertNil(tools.browserWorkspace)
        let workspace = makeWorkspace()
        tools.embeddedBrowser = AskEmbeddedBrowserTool(workspace: workspace)
        names = await tools.definitions(conversationId: nil).map(\.name)
        XCTAssertTrue(names.contains("web_browser"))
        XCTAssertTrue(tools.browserWorkspace === workspace)
    }
}
