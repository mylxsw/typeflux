import AppKit
@testable import Typeflux

final class FixtureLocalModels: LocalSTTModelManaging {
    func prepareModel(settingsStore _: SettingsStore,
                      onUpdate _: (@Sendable (LocalSTTPreparationUpdate) -> Void)?) async throws {}
    func preparedModelInfo(settingsStore: SettingsStore) -> LocalSTTPreparedModelInfo? {
        guard isModelAvailable(settingsStore.localSTTModel) else { return nil }
        return LocalSTTPreparedModelInfo(storagePath: "/fixture/local-model", sourceDisplayName: "Fixture")
    }

    func isModelAvailable(_ model: LocalSTTModel) -> Bool {
        model == .senseVoiceSmall
    }

    func deleteModelFiles(_: LocalSTTModel) throws {}
    func storagePath(for _: LocalSTTConfiguration) -> String {
        "/fixture/local-model"
    }
}
