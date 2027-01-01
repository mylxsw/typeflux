import Combine
import Foundation

@MainActor
final class OnboardingTryModel: ObservableObject {
    enum Feature: String, CaseIterable, Identifiable {
        case voice
        case launcher
        case ring
        case chat

        var id: String {
            rawValue
        }

        var appFeature: AppFeature {
            switch self {
            case .voice: .voice
            case .launcher: .launcher
            case .ring: .ring
            case .chat: .chat
            }
        }

        var iconSymbol: String {
            switch self {
            case .voice: "mic"
            case .launcher: "magnifyingglass"
            case .ring: "circle.circle"
            case .chat: "bubble.left.and.bubble.right"
            }
        }
    }

    weak var session: OnboardingViewModel?

    @Published var canContinue: Bool?
    @Published var isBusy = false
    @Published var primaryAction: (() -> Void)?

    @Published var selectedFeature: Feature = .voice
    @Published private(set) var triedFeatures: Set<Feature> = []

    private var ringSubscription: AnyCancellable?

    init(session: OnboardingViewModel) {
        self.session = session
        ringSubscription = NotificationCenter.default.publisher(for: .ringSettingsDidChange,
                                                                object: session.settingsStore)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var ringConfiguration: RingConfiguration {
        session?.settingsStore.ringConfiguration ?? RingConfiguration()
    }

    func isTried(_ feature: Feature) -> Bool {
        if feature == .voice {
            return session?.voicePracticeSucceeded == true
        }
        return triedFeatures.contains(feature)
    }

    func markTried(_ feature: Feature) {
        guard feature != .voice, isConnected(feature) else { return }
        triedFeatures.insert(feature)
    }

    var isVoiceConnected: Bool {
        guard let session else { return false }
        if session.serviceRoute == .launcherOnly {
            return false
        }
        if session.speechSkipped {
            return false
        }
        if session.serviceRoute == .custom, !session.speechConfigured {
            return false
        }
        return true
    }

    var isAIConnected: Bool {
        guard let session else { return false }
        if session.serviceRoute == .launcherOnly {
            return false
        }
        if session.aiSkipped {
            return false
        }
        if session.serviceRoute == .custom, !session.languageConfigured {
            return false
        }
        return true
    }

    func isConnected(_ feature: Feature) -> Bool {
        switch feature {
        case .voice: isVoiceConnected
        case .launcher: true
        case .ring: true
        case .chat: isAIConnected
        }
    }

    func shortcutKeys(for feature: Feature) -> [String] {
        guard let session else { return [] }
        switch feature {
        case .voice:
            return session.settingsStore.activationHotkey.map(HotkeyFormat.components) ?? []
        case .launcher:
            return session.launcherHotkey.map(HotkeyFormat.components) ?? []
        case .ring:
            return session.ringHotkey.map(HotkeyFormat.components) ?? []
        case .chat:
            let launcher = session.launcherHotkey.map(HotkeyFormat.components) ?? []
            return launcher.isEmpty ? [] : launcher + ["↩"]
        }
    }

    func selectFeature(_ feature: Feature) {
        selectedFeature = feature
    }

    /// Features the current setup can practice come first; the rest wait for AI setup.
    var availableFeatures: [Feature] {
        selectedFeatures.filter(isConnected)
    }

    var unavailableFeatures: [Feature] {
        selectedFeatures.filter { !isConnected($0) }
    }

    private var selectedFeatures: [Feature] {
        guard let session else { return [] }
        return Feature.allCases.filter { session.selectedFeatures.contains($0.appFeature) }
    }

    /// The practice opens on something the user can finish right away.
    var defaultFeature: Feature {
        if session?.serviceRoute == .launcherOnly, selectedFeatures.contains(.launcher) {
            return .launcher
        }
        return availableFeatures.first ?? selectedFeatures.first ?? .launcher
    }

    func prepareForEntry() {
        selectedFeature = defaultFeature
    }
}
