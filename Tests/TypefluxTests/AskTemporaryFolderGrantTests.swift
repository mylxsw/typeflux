import Foundation
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct AskTemporaryFolderGrantTests {
    @Test func revokingTemporaryGrantLeavesSettingsFolderAvailable() async throws {
        let root = try AskAttachmentFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let settings = SettingsStore(defaults: defaults)
        settings.askFileAccessFolders = [root.path]
        let tools = AskLocalTools(registry: MCPRegistry(settingsStore: .init(defaults: defaults)),
                                  settings: settings, owner: { "owner" })
        let fixture = try AskTestFixture(modelLibrary: AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false), toolsOverride: tools)
        defer { fixture.model.resetSession() }
        await fixture.api.seed(.init(id: "c", title: "Folder fixture", revision: 1, updatedAt: Date(), messages: []))
        await fixture.model.select("c")
        try tools.stageFolders([root.path], lifetime: .conversationSession, ownerId: "owner",
                               deviceId: "device", conversationId: "c", messageID: "m", generation: UUID())
        try tools.admitFolders(messageID: "m", conversationId: "c", runId: "r")
        #expect(fixture.model.hasSettingsFolder(root.path))
        #expect(fixture.model.hasSettingsFolder(root.appendingPathComponent("nested").path))
        #expect(fixture.model.temporaryFolderGrants().count == 1)

        let grant = try #require(fixture.model.temporaryFolderGrants().first)
        fixture.model.revokeTemporaryFolder(grant.id)
        #expect(fixture.model.temporaryFolderGrants().isEmpty)
        #expect(tools.fileTools(conversationId: "c").roots.contains(root.path))
    }
}
