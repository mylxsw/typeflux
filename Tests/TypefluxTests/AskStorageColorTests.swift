import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Typeflux

/// GUL-426: where a conversation is kept is marked by one quiet tint family (Sky, Sage,
/// Sand), only where it needs telling apart; the composer and send button stay neutral.
@Suite("Ask storage colours", .serialized, .exclusiveUIState)
@MainActor
struct AskStorageColorTests {
    /// A fixture with one of the user's own models, so a conversation can be kept on this Mac.
    private func fixture(signedIn: Bool = true) throws -> AskTestFixture {
        let defaults = try #require(UserDefaults(suiteName: "ask-storage-colour-" + UUID().uuidString))
        let profile = AskModelProfile(name: "My model", baseURL: "https://models.example/v1", model: "my-model")
        defaults.set(try JSONEncoder().encode([profile]), forKey: "llm.model.profiles")
        let library = AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false)
        return try AskTestFixture(localOnly: !signedIn, modelLibrary: library)
    }

    @Test func onlyAStorageThatNeedsTellingApartIsMarked() {
        #expect(AskStorageKind.marked(.cloud, signedIn: true) == nil)
        #expect(AskStorageKind.marked(.cloud, signedIn: false) == nil)
        #expect(AskStorageKind.marked(.local, signedIn: true) == nil)
        #expect(AskStorageKind.marked(.local, signedIn: false) == nil, "signed out every chat is on this Mac")
        #expect(AskStorageKind.marked(.temporary, signedIn: true) == .temporary)
        #expect(AskStorageKind.marked(.temporary, signedIn: false) == .temporary)
    }

    @Test func theModelMarksTheComposersStorage() throws {
        let signedIn = try fixture()
        defer { signedIn.model.resetSession() }
        #expect(signedIn.model.markedStorage(launcher: false) == nil)
        signedIn.model.chooseStorage(.local, launcher: false)
        #expect(signedIn.model.markedStorage(launcher: false) == nil)
        signedIn.model.chooseStorage(.temporary, launcher: false)
        #expect(signedIn.model.markedStorage(launcher: false) == .temporary)

        let signedOut = try fixture(signedIn: false)
        defer { signedOut.model.resetSession() }
        #expect(signedOut.model.markedStorage(launcher: false) == nil)
        signedOut.model.chooseStorage(.temporary, launcher: false)
        #expect(signedOut.model.markedStorage(launcher: false) == .temporary)
    }

    // MARK: - Orb

    // MARK: - Surfaces
}
