@testable import Typeflux
import WebKit
import XCTest

@MainActor
final class AskSidePanelTests: XCTestCase {
    private func makeBrowser() -> AskBrowserWorkspace {
        let name = "AskSidePanelTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return AskBrowserWorkspace(policy: AskBrowserSitePolicy(defaults: defaults), dataStore: .nonPersistent())
    }

    private func target(_ path: String) -> AskSidePanelFileAccess.Target {
        .init(root: "/workspace", relativePath: path)
    }

    func testFilesTabIsPinnedShownFirstAndCannotClose() {
        let panel = AskSidePanel(browser: nil)
        XCTAssertNil(panel.selection)
        XCTAssertEqual(panel.tabs.map(\.id), [.files])
        panel.prepareForPresentation()
        XCTAssertEqual(panel.selection, .files)
        XCTAssertFalse(panel.canCloseSelection)
        panel.closeSelected()
        panel.close(.files)
        XCTAssertEqual(panel.tabs.map(\.id), [.files])
        XCTAssertNil(panel.selectedFileTab)
        // Without a browser there are no web tabs.
        XCTAssertNil(try panel.newWebTab())
        panel.presentBrowser()
        XCTAssertEqual(panel.selection, .files)
    }

    func testOpeningAFileTwiceSwitchesToItsTab() throws {
        let panel = AskSidePanel(browser: nil)
        let report = try panel.open(target("outputs/report.html"), conversationId: "c1")
        XCTAssertEqual(report.kind, .html)
        XCTAssertEqual(report.name, "report.html")
        let data = try panel.open(target("inputs/data.csv"), conversationId: "c1")
        XCTAssertEqual(panel.selection, .file(data.id))
        let again = try panel.open(target("outputs/report.html"), conversationId: "c1")
        XCTAssertTrue(again === report)
        XCTAssertEqual(panel.selection, .file(report.id))
        XCTAssertEqual(panel.fileTabs.count, 2)
        XCTAssertTrue(panel.selectedFileTab === report)
        XCTAssertTrue(panel.canCloseSelection)
        // The same path in another conversation's workspace is another file.
        let other = try panel.open(target("outputs/report.html"), conversationId: "c2")
        XCTAssertFalse(other === report)
        let forced = try panel.open(target("work/notes"), conversationId: "c1", kind: .text)
        XCTAssertEqual(forced.kind, .text)
    }

    func testFileTabsAreCapped() throws {
        let panel = AskSidePanel(browser: nil)
        for index in 0 ..< AskSidePanel.maxFileTabs {
            try panel.open(target("outputs/\(index).txt"), conversationId: "c1")
        }
        XCTAssertThrowsError(try panel.open(target("outputs/extra.txt"), conversationId: "c1")) { error in
            XCTAssertEqual(error as? AskSidePanel.PanelError, .tooManyFileTabs)
        }
        // An open file still switches over at the cap.
        XCTAssertNoThrow(try panel.open(target("outputs/0.txt"), conversationId: "c1"))
        panel.close(.file(panel.fileTabs[3].id))
        XCTAssertNoThrow(try panel.open(target("outputs/extra.txt"), conversationId: "c1"))
    }

    func testClosingSelectsTheTabBeforeOrFiles() throws {
        let panel = AskSidePanel(browser: nil)
        let first = try panel.open(target("a.txt"), conversationId: "c1")
        let second = try panel.open(target("b.txt"), conversationId: "c1")
        let third = try panel.open(target("c.txt"), conversationId: "c1")
        panel.select(.file(second.id))
        panel.closeSelected()
        XCTAssertEqual(panel.selection, .file(first.id))
        // Closing a tab that is not selected keeps the selection.
        panel.close(.file(third.id))
        XCTAssertEqual(panel.selection, .file(first.id))
        panel.close(.file(first.id))
        XCTAssertEqual(panel.selection, .files)
        XCTAssertTrue(panel.fileTabs.isEmpty)
        panel.select(.file(first.id)) // Closed: ignored.
        XCTAssertEqual(panel.selection, .files)
    }

    func testChangingConversationClosesOtherConversationsFiles() async throws {
        let panel = AskSidePanel(browser: nil)
        try panel.open(target("a.txt"), conversationId: "c1")
        let kept = try panel.open(target("b.txt"), conversationId: "c2")
        await panel.refreshFiles(conversationId: "c1") {
            (URL(fileURLWithPath: "/workspace"), [AskWorkspaceFile(relativePath: "inputs/a.txt", size: 1,
                                                                    modifiedAt: Date(), origin: .upload, messageId: nil)])
        }
        XCTAssertEqual(panel.files.count, 1)
        panel.retainFiles(conversationId: "c2")
        XCTAssertEqual(panel.fileTabs.map(\.id), [kept.id])
        XCTAssertTrue(panel.files.isEmpty)
        XCTAssertNil(panel.filesRoot)
        XCTAssertEqual(panel.filesConversationId, "c2")
        panel.retainFiles(conversationId: nil)
        XCTAssertTrue(panel.fileTabs.isEmpty)
        XCTAssertEqual(panel.selection, .files)
    }

    func testFileRefreshKeepsOnlyTheLatestResult() async throws {
        let panel = AskSidePanel(browser: nil)
        let file = AskWorkspaceFile(relativePath: "outputs/new.txt", size: 1, modifiedAt: Date(), origin: .generated,
                                    messageId: nil)
        let gate = AsyncStream<Void>.makeStream()
        let slow = Task { @MainActor in
            await panel.refreshFiles(conversationId: "c1") {
                for await _ in gate.stream { break }
                return (URL(fileURLWithPath: "/old"), [])
            }
        }
        await Task.yield()
        XCTAssertTrue(panel.filesLoading)
        await panel.refreshFiles(conversationId: "c1") { (URL(fileURLWithPath: "/new"), [file]) }
        gate.continuation.yield()
        await slow.value
        XCTAssertEqual(panel.files, [file])
        XCTAssertEqual(panel.filesRoot?.path, "/new")
        XCTAssertFalse(panel.filesLoading)

        struct Failure: LocalizedError { var errorDescription: String? { "disk unavailable" } }
        await panel.refreshFiles(conversationId: "c1") { throw Failure() }
        XCTAssertEqual(panel.filesError, "disk unavailable")
        await panel.refreshFiles(conversationId: "c1") { nil }
        XCTAssertNil(panel.filesError)
        XCTAssertTrue(panel.files.isEmpty)
        await panel.refreshFiles(conversationId: nil) { XCTFail("No conversation, nothing to load"); return nil }
        XCTAssertNil(panel.filesRoot)
    }

    func testFileTabsReloadAndKeepTheirMode() throws {
        let panel = AskSidePanel(browser: nil)
        let tab = try panel.open(target("README.md"), conversationId: "c1")
        XCTAssertEqual(tab.kind, .markdown)
        tab.showsSource = true
        panel.reloadFileTabs()
        XCTAssertEqual(tab.revision, 1)
        XCTAssertTrue(tab.showsSource)
    }

    func testFullBrowserReportsAnError() throws {
        let panel = AskSidePanel(browser: makeBrowser())
        for _ in 0 ..< AskBrowserWorkspace.maxTabs { try panel.newWebTab() }
        XCTAssertThrowsError(try panel.newWebTab())
        panel.browser?.tabs.forEach { panel.browser?.close($0) }
    }
}


extension AskSidePanelTests {
    private func artifact(_ id: String, type: String = "text/html") -> AskArtifactRef {
        AskArtifactRef(id: id, ownerId: "owner", conversationId: "c1", runId: "run", version: "v", mediaType: type,
                       sizeBytes: 12, sha256: "sha", cleanup: "device_30_days")
    }

    func testArtifactsOpenAsTabsOncePerConversation() throws {
        let panel = AskSidePanel(browser: nil)
        let file = try panel.open(target("outputs/a.md"), conversationId: "c1")
        let report = try panel.open(artifact: artifact("a1"), name: "index.html", conversationId: "c1")
        XCTAssertEqual(panel.selection, .artifact(report.id))
        XCTAssertEqual(panel.tabs.map(\.id), [.files, .file(file.id), .artifact(report.id)])
        if case let .artifact(tab)? = panel.selectedTab { XCTAssertTrue(tab === report) } else { XCTFail("Artifact shown") }
        XCTAssertTrue(panel.canCloseSelection)
        panel.showFiles()
        XCTAssertTrue(try panel.open(artifact: artifact("a1"), name: "other", conversationId: "c1") === report,
                      "The same artifact switches to its tab")
        XCTAssertEqual(panel.selection, .artifact(report.id))
        let elsewhere = try panel.open(artifact: artifact("a1"), name: "index.html", conversationId: "c2")
        XCTAssertFalse(elsewhere === report)

        // Changing conversation closes artifact tabs of the others.
        panel.retainFiles(conversationId: "c2")
        XCTAssertEqual(panel.tabs.map(\.id), [.files, .artifact(elsewhere.id)])
        panel.closeSelected()
        XCTAssertEqual(panel.tabs.map(\.id), [.files])
        XCTAssertEqual(panel.selection, .files)
    }

    func testArtifactAndFileTabsShareTheCap() throws {
        let panel = AskSidePanel(browser: nil)
        for index in 0 ..< AskSidePanel.maxFileTabs - 1 {
            try panel.open(target("outputs/\(index).txt"), conversationId: "c1")
        }
        try panel.open(artifact: artifact("last"), name: "last", conversationId: "c1")
        XCTAssertThrowsError(try panel.open(artifact: artifact("more"), name: "more", conversationId: "c1")) {
            XCTAssertEqual($0 as? AskSidePanel.PanelError, .tooManyFileTabs)
        }
        XCTAssertThrowsError(try panel.open(target("outputs/more.txt"), conversationId: "c1"))
    }
}
