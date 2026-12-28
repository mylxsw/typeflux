import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Settings rendered behavior", .serialized, .exclusiveUIState)
@MainActor
struct SettingsBehaviorTests {
    private typealias RenderedUI = SettingsBehaviorTestSupport

    private func makeModel(_ settings: SettingsStore) -> StudioViewModel {
        StudioViewModel(
            settingsStore: settings,
            historyStore: SettingsBehaviorHistoryStore(),
            initialSection: .settings,
            modelLibrary: AskModelLibrary(defaults: settings.defaults, automaticallyLoadsCatalog: false)
        )
    }
}


private final class SettingsBehaviorHistoryStore: HistoryStore {
    func save(record _: HistoryRecord) {}
    func list() -> [HistoryRecord] {
        []
    }

    func list(limit _: Int, offset _: Int, searchQuery _: String?) -> [HistoryRecord] {
        []
    }

    func record(id _: UUID) -> HistoryRecord? {
        nil
    }

    func delete(id _: UUID) {}
    func purge(olderThanDays _: Int) {}
    func clear() {}
    func exportMarkdown() throws -> URL {
        throw UnusedExport()
    }

    private struct UnusedExport: Error {}
}
