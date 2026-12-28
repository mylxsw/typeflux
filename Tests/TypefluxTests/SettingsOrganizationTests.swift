import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct SettingsOrganizationTests {
    private typealias UI = SettingsBehaviorTestSupport

    private func withModel(section: StudioSection = .settings,
                           _ check: (SettingsStore, StudioViewModel) async throws -> Void) async throws {
        try await UI.withFixture { store in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-organization-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            store.appLanguage = .simplifiedChinese
            AppLocalization.shared.setLanguage(.simplifiedChinese)
            let model = StudioViewModel(settingsStore: store, historyStore: SQLiteHistoryStore(baseDir: root),
                                        initialSection: section,
                                        modelLibrary: AskModelLibrary(defaults: store.defaults, automaticallyLoadsCatalog: false))
            try await check(store, model)
        }
    }

    @Test func `changing input personas persists without switching or discarding the editor draft`() async throws {
        try await withModel(section: .personas) { store, model in
            let target = try #require(model.personas.first)
            model.beginCreatingPersona()
            model.personaDraftName = "Unsaved persona"
            model.personaDraftPrompt = "Keep these unsaved instructions."
            let selectedID = model.selectedPersonaID
            model.setDefaultPersonaSelection(target.id)
            model.setAuxiliaryPersona(target.id.uuidString)
            try await Task.sleep(for: .milliseconds(50))
            #expect(store.activePersonaID == target.id.uuidString)
            #expect(store.personaRewriteEnabled)
            #expect(store.personaSelectionIsExplicit)
            #expect(store.auxiliaryPersonaID == target.id.uuidString)
            #expect(model.defaultPersonaSelectionID == target.id)
            #expect(model.selectedPersonaID == selectedID)
            #expect(model.isCreatingPersonaDraft)
            #expect(model.personaDraftName == "Unsaved persona")
            #expect(model.personaDraftPrompt == "Keep these unsaved instructions.")
            model.setDefaultPersonaSelection(nil)
            #expect(!store.personaRewriteEnabled)
            #expect(model.defaultPersonaSelectionID == nil)
            #expect(model.isCreatingPersonaDraft)
            #expect(model.personaDraftPrompt == "Keep these unsaved instructions.")
            model.setDefaultPersonaSelection(UUID())
            #expect(!store.personaRewriteEnabled)
            model.savePersonaDraft()
            try await Task.sleep(for: .milliseconds(50))
            let editingID = model.selectedPersonaID
            model.personaDraftPrompt = "Unsaved edits to an existing persona."
            model.setDefaultPersonaSelection(target.id)
            model.setAuxiliaryPersona(target.id.uuidString)
            try await Task.sleep(for: .milliseconds(50))
            #expect(model.selectedPersonaID == editingID)
            #expect(model.personaDraftPrompt == "Unsaved edits to an existing persona.")
            #expect(model.hasPersonaDraftChanges)
        }
    }
}
