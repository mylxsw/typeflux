import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Typeflux

/// Each conversation is kept either in Typeflux Cloud or on this Mac. Signed in, both
/// kinds share one history; the place is chosen before the first message and then fixed.
@Suite("Ask conversation storage", .serialized, .exclusiveUIState)
@MainActor
struct AskConversationStorageTests {
    /// A signed-in fixture with one of the user's own models, so a private conversation can send.
    private func fixture(privateByDefault: Bool = false) throws -> (AskTestFixture, String) {
        let suite = "ask-storage-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let profile = AskModelProfile(name: "My model", baseURL: "https://models.example/v1", model: "my-model")
        defaults.set(try JSONEncoder().encode([profile]), forKey: "llm.model.profiles")
        let library = AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false)
        let fixture = try AskTestFixture(modelLibrary: library)
        fixture.model.commandSources = AskCommandSources(privateByDefault: { privateByDefault })
        return (fixture, profile.reference)
    }

    private func summary(_ id: String, _ offset: TimeInterval) -> AskConversation {
        AskConversation(id: id, title: id.uppercased(), revision: 1,
                        updatedAt: Date(timeIntervalSince1970: 1_800_000_000 + offset), messages: [])
    }

    @Test func aPrivateConversationGoesToThisMacOnly() async throws {
        let (fixture, own) = try fixture()
        fixture.model.newConversation(storesLocally: true)
        #expect(fixture.model.storesLocally(launcher: false))
        #expect(fixture.model.cloudAvailable, "signed in, a private conversation may use Cloud models")
        fixture.model.draft.text = "Keep this here"
        fixture.model.draft.modelRef = own
        fixture.model.submitDraft()
        try await fixture.wait { fixture.model.busyIds.isEmpty && fixture.model.selected?.run?.status == "completed" }
        let id = try #require(fixture.model.selectedId)
        #expect(await fixture.localAPI.sends.count == 1)
        #expect(await fixture.api.sends.isEmpty)
        #expect(fixture.model.isLocal(id))
        #expect(fixture.model.localConversationIds == [id])
        // Its copy lives in the local partition, never under the account.
        #expect(try await fixture.cache.load(id: id, owner: AskRoutedAPI.localOwner) != nil)
        #expect(try await fixture.cache.load(id: id, owner: fixture.sessionState.owner) == nil)
        // Started conversations keep their place.
        #expect(!fixture.model.canChangeStorage(launcher: false))
        fixture.model.setStoresLocally(false, launcher: false)
        #expect(fixture.model.storesLocally(launcher: false))
    }

    @Test func aPrivateConversationsToolsRunUnderTheAccount() async throws {
        let (fixture, own) = try fixture()
        // Project and artifact scopes are read back with the account, so tools bind to it too.
        await fixture.localAPI.setTool(.init(id: "call", function: .init(name: "browser", arguments: #"{"action":"read"}"#)))
        fixture.model.newConversation(storesLocally: true)
        fixture.model.setPermissionMode(.strict, launcher: false)
        fixture.model.draft.text = "Read this page"
        fixture.model.draft.modelRef = own
        fixture.model.submitDraft()
        try await fixture.wait { !fixture.model.pendingApprovals.isEmpty }
        let id = try #require(fixture.model.selectedId)
        #expect(fixture.model.isLocal(id))
        #expect(fixture.tools.executionScope?.ownerId == fixture.sessionState.owner)
        #expect(fixture.tools.executionScope?.conversationId == id)
        fixture.model.approve(conversationId: id, allowed: false)
        try await fixture.wait { fixture.model.busyIds.isEmpty }
        #expect(await fixture.api.results.isEmpty)
    }

    @Test func aCloudConversationNeverTouchesTheLocalEngine() async throws {
        let (fixture, _) = try fixture()
        fixture.model.newConversation()
        #expect(!fixture.model.storesLocally(launcher: false))
        #expect(fixture.model.cloudAvailable)
        fixture.model.draft.text = "Sync this"
        fixture.model.submitDraft()
        try await fixture.wait { fixture.model.busyIds.isEmpty && fixture.model.selected?.run?.status == "completed" }
        let id = try #require(fixture.model.selectedId)
        #expect(await fixture.api.sends.count == 1)
        #expect(await fixture.localAPI.sends.isEmpty)
        #expect(!fixture.model.isLocal(id))
        #expect(try await fixture.cache.load(id: id, owner: fixture.sessionState.owner) != nil)
    }

    @Test func theDefaultAndTheDraftChoiceDecideNewConversations() throws {
        let (fixture, own) = try fixture(privateByDefault: true)
        #expect(fixture.model.storesLocally(launcher: true))
        #expect(fixture.model.storesLocally(launcher: false))
        fixture.model.setStoresLocally(false, launcher: true)
        #expect(!fixture.model.storesLocally(launcher: true))
        #expect(fixture.model.storesLocally(launcher: false))
        // Signed in, a Cloud reference in a private draft stays: it runs through the
        // stateless device endpoint and keeps no history on the server (GUL-460).
        #expect(fixture.model.modelReference(launcher: false).hasPrefix("cloud:"))
        fixture.model.newConversation(storesLocally: false)
        #expect(!fixture.model.storesLocally(launcher: false))
        #expect(fixture.model.localFallback("cloud:default", hasImage: false, local: false) == "cloud:default")
        #expect(fixture.model.localFallback("cloud:default", hasImage: false, local: true) == "cloud:default")
        // Signed out, there is no session to pay for Cloud models: it falls back to the user's own.
        let signedOut = try AskTestFixture(localOnly: true, modelLibrary: fixture.model.modelLibrary)
        #expect(signedOut.model.localFallback("cloud:default", hasImage: false, local: true) == own)
    }

    @Test func historyListsBothKindsWithoutMovingRows() async throws {
        let (fixture, _) = try fixture()
        await fixture.api.seed(summary("a", 30))
        await fixture.api.seed(summary("b", 10))
        await fixture.localAPI.seed(summary("p", 20))
        await fixture.model.refreshHistory()
        #expect(fixture.model.conversations.map(\.id) == ["a", "p", "b"])
        #expect(fixture.model.localConversationIds == ["p"])
        #expect(fixture.model.isLocal("p") && !fixture.model.isLocal("a"))

        // A local list that fails to load keeps the private rows it already had.
        await fixture.localAPI.setFailList(true)
        await fixture.model.refreshHistory()
        #expect(fixture.model.conversations.map(\.id) == ["a", "p", "b"])
        await fixture.localAPI.setFailList(false)

        // Deleted elsewhere: the next read drops it.
        try await fixture.localAPI.delete(conversationId: "p", token: "")
        await fixture.model.refreshHistory()
        #expect(fixture.model.conversations.map(\.id) == ["a", "b"])
    }

    @Test func everyLocalPageIsListed() async throws {
        let (fixture, _) = try fixture()
        for index in 0 ..< 55 { await fixture.localAPI.seed(summary("p\(index)", TimeInterval(index))) }
        await fixture.model.refreshHistory()
        #expect(fixture.model.localConversationIds.count == 55)
        #expect(fixture.model.conversations.count == 55)
    }

    @Test func theWorkspaceKeepsNewAndExistingPrivateConversationsLocal() async throws {
        let (fixture, _) = try fixture()
        await fixture.api.seed(summary("a", 30))
        await fixture.localAPI.seed(summary("p", 20))
        await fixture.model.refreshHistory()
        await fixture.model.select("p")
        for newConversation in [false, true] {
            if newConversation { fixture.model.newConversation(storesLocally: true) }
            fixture.model.draft.text = "Keep this draft private"
            #expect(fixture.model.storesLocally(launcher: false))
            #expect(fixture.model.selectedId == (newConversation ? nil : "p"))
        }
    }

    @Test func settingsStoreTheDefault() throws {
        let defaults = try #require(UserDefaults(suiteName: "ask-storage-settings-" + UUID().uuidString))
        let settings = SettingsStore(defaults: defaults)
        #expect(!settings.askNewConversationsStayLocal)
        // The key predates per-conversation storage; local mode carries over.
        settings.defaults.set(true, forKey: "ask.localMode")
        #expect(settings.askNewConversationsStayLocal)
        let view = AskToolsSettingsView(settings: settings)
        view.setNewConversationsStayLocal(false)
        #expect(!settings.askNewConversationsStayLocal)
        view.setNewConversationsStayLocal(true)
        #expect(settings.askNewConversationsStayLocal)
        #expect(AskToolsSettingsView.storageName(local: true) == L("ask.storage.local"))
        #expect(AskToolsSettingsView.storageName(local: false) == L("ask.storage.cloud"))
    }

    @Test func cachedHistoryShowsPrivateRowsBeforeTheNetworkAnswers() async throws {
        let (fixture, _) = try fixture()
        try await fixture.cache.save(summary("p", 20), owner: AskRoutedAPI.localOwner)
        try await fixture.cache.save(summary("a", 30), owner: fixture.sessionState.owner)
        await fixture.api.setFailList(true)
        await fixture.model.refreshHistory()
        #expect(fixture.model.conversations.map(\.id) == ["a", "p"])
        #expect(fixture.model.localConversationIds.contains("p"))
    }

    @Test func selectingAndDeletingAPrivateConversationUseTheLocalEngine() async throws {
        let (fixture, _) = try fixture()
        await fixture.localAPI.seed(summary("p", 20))
        await fixture.model.refreshHistory()
        await fixture.model.select("p")
        #expect(fixture.model.selected?.id == "p")
        #expect(fixture.model.storesLocally(launcher: false))
        #expect(!fixture.model.canChangeStorage(launcher: false))

        // Its follow-up draft is saved with it, in the local partition.
        fixture.model.draft.text = "later"
        fixture.model.persistDrafts()
        for _ in 0 ..< 400 {
            if try await fixture.cache.draft(key: "p", owner: AskRoutedAPI.localOwner) != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try await fixture.cache.draft(key: "p", owner: AskRoutedAPI.localOwner)?.text == "later")

        await fixture.model.delete("p")
        #expect(await fixture.localAPI.values["p"] == nil)
        #expect(fixture.model.conversations.isEmpty)
        #expect(fixture.model.localConversationIds.isEmpty)
        #expect(fixture.model.selectedId == nil)
    }

    @Test func selectingLocalHistoryDuringSignInKeepsItsLocalRouteAndReloadsHistory() async throws {
        let (fixture, _) = try fixture()
        fixture.sessionState.owner = AskRoutedAPI.localOwner
        fixture.sessionState.token = ""
        await fixture.localAPI.seed(summary("p", 20))
        await fixture.model.refreshHistory()
        #expect(fixture.model.conversations.map(\.id) == ["p"])

        fixture.sessionState.owner = "owner"
        fixture.sessionState.token = "token"
        await fixture.model.select("p")

        #expect(fixture.model.selected?.id == "p")
        #expect(fixture.model.isLocal("p"))
        #expect(fixture.model.error == nil)
        try await fixture.wait { fixture.model.conversations.contains { $0.id == "p" } }
    }

    @Test func accountRefreshKeepsTheSelectedLocalConversationAfterSignIn() async throws {
        let (fixture, _) = try fixture()
        fixture.sessionState.owner = AskRoutedAPI.localOwner
        fixture.sessionState.token = ""
        await fixture.localAPI.seed(summary("p", 20))
        await fixture.model.refreshHistory()
        await fixture.model.select("p")
        #expect(fixture.model.selected?.id == "p")

        fixture.sessionState.owner = "owner"
        fixture.sessionState.token = "token"
        await fixture.model.refreshAfterAccountChange()

        #expect(fixture.model.selected?.id == "p")
        #expect(fixture.model.isLocal("p"))
        #expect(fixture.model.conversations.contains { $0.id == "p" })
        #expect(fixture.model.error == nil)
    }

    @Test func signedOutEverythingStaysOnThisMac() async throws {
        let fixture = try AskTestFixture(localOnly: true)
        defer { fixture.model.resetSession() }
        #expect(!fixture.model.isSignedIn)
        #expect(fixture.model.storesLocally(launcher: false))
        #expect(fixture.model.storesLocally(launcher: true))
        #expect(fixture.model.isLocal("any"))
        #expect(!fixture.model.canChangeStorage(launcher: true))
        fixture.model.newConversation(storesLocally: false)
        #expect(fixture.model.draft.storesLocally == nil)
        #expect(fixture.model.storesLocally(launcher: false))
        let context = fixture.model.commandContext(launcher: false)
        #expect(context.localMode)
        #expect(context.storageLocked == L("ask.storage.signedOut"))
        #expect(!context.hasLocalConversation)
        await fixture.api.seed(summary("signed-out", 0))
        await fixture.model.select("signed-out")
        #expect(!AskCommandCatalog.commands(fixture.model.commandContext(launcher: false)).contains { $0.name == "sync" })
        let sync = AskCommand(action: .uploadConversation, name: "sync", title: "", symbol: "", group: .conversation)
        var confirmations = 0
        fixture.model.uploadConfirmation = { confirmations += 1; return true }
        fixture.model.runCommand(sync, launcher: false)
        #expect(confirmations == 0)
    }

    @Test func theLocalCommandIsLockedOnceAConversationStarted() async throws {
        let (fixture, _) = try fixture()
        await fixture.api.seed(summary("a", 30))
        await fixture.model.select("a")
        let context = fixture.model.commandContext(launcher: false)
        #expect(!context.localMode)
        #expect(!context.canAttachFolders)
        #expect(!AskCommandCatalog.commands(context).contains { $0.name == "folder" })
        #expect(context.storageLocked == L("ask.storage.locked"))
        #expect(!AskCommandCatalog.commands(context).contains { $0.action == .localMode })
        let command = AskCommand(action: .localMode, name: "local", title: "", symbol: "", group: .model)
        fixture.model.runCommand(command, launcher: false)
        #expect(!fixture.model.storesLocally(launcher: false))
        // The launcher always starts a new conversation, so it can still choose.
        #expect(fixture.model.commandContext(launcher: true).storageLocked == nil)
        fixture.model.newConversation()
        let open = try #require(AskCommandCatalog.commands(fixture.model.commandContext(launcher: false))
            .first { $0.action == .localMode })
        #expect(open.enabled)
        fixture.model.runCommand(open, launcher: false)
        #expect(fixture.model.storesLocally(launcher: false))
        fixture.model.runCommand(open, launcher: false)
        #expect(!fixture.model.storesLocally(launcher: false))
        #expect(fixture.model.commandFeedback == L("ask.command.localOff"))
    }

    @Test func statusDescribesTheComposersConversation() throws {
        let (fixture, own) = try fixture()
        let cloud = AskLocalModeStatus.make(model: fixture.model, signedIn: true)
        #expect(!cloud.local && cloud.changeable && !cloud.offersSignIn)
        #expect(cloud.usesCloudModel && cloud.usesOnlineModel)
        #expect(cloud.summaryKey == "ask.storage.card.choose")
        fixture.model.setStoresLocally(true, launcher: false)
        let localCloud = AskLocalModeStatus.make(model: fixture.model, signedIn: true)
        #expect(localCloud.local && localCloud.usesCloudModel, "a private draft keeps its Cloud model")
        fixture.model.draft.modelRef = own
        let local = AskLocalModeStatus.make(model: fixture.model, signedIn: true)
        #expect(local.local && local.source == "My model")
        #expect(!local.usesCloudModel && local.usesCustomModel)
        #expect(AskLocalModeStatus(source: "", offersSignIn: false).summaryKey
            == "ask.storage.card.lockedLocal")
        #expect(AskLocalModeStatus(source: "", offersSignIn: false, local: false).summaryKey
            == "ask.storage.card.lockedCloud")
        #expect(AskLocalModeStatus(source: "", offersSignIn: true).summaryKey
            == "ask.local.card.body")
    }

    @Test func rowsAreInsertedByDateAndFiltered() {
        let date = { (offset: TimeInterval) in Date(timeIntervalSince1970: 1_800_000_000 + offset) }
        let list = [AskConversationSummary(id: "a", title: "A", updatedAt: date(30)),
                    AskConversationSummary(id: "b", title: "B", updatedAt: date(10))]
        let added = AskConversationModel.insertingByDate(
            [.init(id: "p", title: "P", updatedAt: date(20)), .init(id: "q", title: "Q", updatedAt: date(0)),
             .init(id: "a", title: "dup", updatedAt: date(99))], into: list)
        #expect(added.map(\.id) == ["a", "p", "b", "q"])
        #expect(added.first?.title == "A")
        let isLocal = { (id: String) in id == "p" || id == "q" }
        #expect(AskHistoryFilter.all.apply(added, isLocal: isLocal).map(\.id) == ["a", "p", "b", "q"])
        #expect(AskHistoryFilter.cloud.apply(added, isLocal: isLocal).map(\.id) == ["a", "b"])
        #expect(AskHistoryFilter.local.apply(added, isLocal: isLocal).map(\.id) == ["p", "q"])
        #expect(AskHistoryFilter.local.titleKey == "ask.history.filter.local")
    }

    @Test func storageCopyExistsInEveryLanguage() throws {
        let keys = ["ask.storage.local", "ask.storage.cloud", "ask.storage.local.detail", "ask.storage.cloud.detail",
                    "ask.storage.help", "ask.storage.card.choose", "ask.storage.card.title",
                    "ask.storage.card.changeHint", "ask.storage.card.localOption", "ask.storage.card.localDetail",
                    "ask.storage.card.temporaryDetail", "ask.storage.card.lockedLocal",
                    "ask.storage.card.lockedCloud", "ask.storage.card.localNote", "ask.storage.card.cloudNote",
                    "ask.local.card.body",
                    "ask.storage.newLocal", "ask.storage.newCloud", "ask.storage.locked", "ask.storage.signedOut",
                    "ask.history.filter", "ask.history.filter.all", "ask.history.filter.cloud",
                    "ask.history.filter.local"]
        for language in AppLanguage.allCases {
            let path = try #require(language.bundleLocalizationCandidates.compactMap {
                Bundle.module.path(forResource: $0, ofType: "lproj")
            }.first)
            let bundle = try #require(Bundle(path: path))
            for key in keys {
                #expect(bundle.localizedString(forKey: key, value: nil, table: nil) != key, "\(key) in \(language)")
            }
        }
    }
}
