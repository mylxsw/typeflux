import Combine
import Foundation

@MainActor
final class FeatureSettingsModel: ObservableObject {
    enum State: Equatable {
        case enabled, disabled, starting, failed, stopping, waiting(FeatureRetirementBlock)
    }

    @Published private(set) var availability: FeatureAvailability
    @Published private var indexWorkEnabled: Bool
    @Published private var startup: [AppFeature: State] = [:]
    @Published private var runningOwners: Set<FeatureRole> = []
    @Published private var work: [FeatureRole: FeatureRetirementBlock] = [:]

    let settings: SettingsStore
    private var starts: [AppFeature: Task<Void, Never>] = [:]
    private var availabilitySubscription: AnyCancellable?
    private var activitySubscription: AnyCancellable?

    init(settings: SettingsStore) {
        self.settings = settings
        availability = settings.featureAvailability
        indexWorkEnabled = settings.fileIndexWorkEnabled
        availabilitySubscription = Publishers.Merge(
            NotificationCenter.default.publisher(for: .featureAvailabilityDidChange),
            NotificationCenter.default.publisher(for: .askLauncherSearchSettingsDidChange)
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.reloadAvailability() }
        activitySubscription = FeatureActivityMirror.shared.agentActivityChanges.sink { [weak self] _ in
            self?.reloadWork()
        }
        reloadWork()
    }

    deinit { starts.values.forEach { $0.cancel() } }

    private func reloadAvailability() {
        if indexWorkEnabled != settings.fileIndexWorkEnabled { indexWorkEnabled = settings.fileIndexWorkEnabled }
        let current = settings.featureAvailability
        guard availability != current else { return }
        availability = current
        for feature in Array(startup.keys) where !current.isEnabled(feature) {
            starts.removeValue(forKey: feature)?.cancel()
            startup[feature] = nil
        }
    }

    private func reloadWork() {
        let mirror = FeatureActivityMirror.shared
        let snapshot = FeatureRole.retirableRoles.reduce(into: [FeatureRole: FeatureRetirementBlock]()) {
            $0[$1] = mirror.retirementBlock(for: $1)
        }
        if work != snapshot { work = snapshot }
    }

    func isEnabled(_ feature: AppFeature) -> Bool {
        feature == .fileIndex ? indexWorkEnabled : availability.isEnabled(feature)
    }

    func state(for feature: AppFeature) -> State {
        if isEnabled(feature) { return startup[feature] ?? .enabled }
        // The background process can stay up for other features' media work.
        guard let role = feature.separateProcess, role != .background else { return .disabled }
        if let activity = work[role] { return .waiting(activity) }
        return runningOwners.contains(role) ? .stopping : .disabled
    }

    func setEnabled(_ enabled: Bool, for feature: AppFeature) {
        update([feature: enabled])
    }

    func enableAll() {
        update(Dictionary(uniqueKeysWithValues: AppFeature.allCases.map { ($0, true) }))
    }

    private func update(_ changes: [AppFeature: Bool]) {
        let before = Set(AppFeature.allCases.filter(isEnabled))
        if changes[.fileIndex] == true, !settings.askQuickFileSearchEnabled {
            settings.askQuickFileSearchEnabled = true
        }
        settings.setFeaturesEnabled(changes)
        reloadAvailability()
        for restored in AppFeature.allCases where !before.contains(restored) && isEnabled(restored) {
            start(restored)
        }
    }

    func retry(_ feature: AppFeature) {
        guard state(for: feature) == .failed else { return }
        start(feature)
    }

    private func start(_ feature: AppFeature) {
        guard FeatureProcess.enabled, let role = feature.separateProcess, starts[feature] == nil else { return }
        // Cancelling a pending stop should keep the existing session and its window.
        if work[role] != nil { return }
        startup[feature] = .starting
        starts[feature] = Task { [weak self] in
            let state: State
            do {
                _ = try await FeatureProcess.route(.init(destination: role, action: "ping"), timeout: .seconds(30))
                state = .enabled
            } catch {
                state = .failed
            }
            guard !Task.isCancelled, let self else { return }
            self.starts[feature] = nil
            self.reloadAvailability()
            if self.isEnabled(feature) {
                self.startup[feature] = state == .enabled ? nil : state
            }
        }
    }

    /// Observe retirement only while there is an unavailable owner to display.
    func observeStopping() async {
        while !Task.isCancelled {
            let owners = await FeatureProcess.supervisor?.runningFeatureOwners() ?? []
            guard !Task.isCancelled else { return }
            if runningOwners != owners { runningOwners = owners }
            reloadWork()
            guard AppFeature.allCases.contains(where: {
                !availability.isEnabled($0) && $0.separateProcess.map(owners.contains) == true && $0 != .fileIndex
            }) else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }
}
