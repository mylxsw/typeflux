import Foundation

enum OnboardingStep: String, CaseIterable {
    case welcome, route, features, cloud, speech, llm, permissions, fileSearch, shortcuts, `try`, recall

    var analyticsName: String { rawValue }
    var isCentered: Bool { self == .route || self == .cloud }

    var table: String {
        "Onboarding" + rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }

    static func visibleSteps(
        for route: OnboardingViewModel.ServiceRoute,
        features: Set<AppFeature>
    ) -> [Self] {
        var steps: [Self] = [.welcome, .route, .features]
        let speech = features.contains(.voice)
        let language = configuresLanguage(for: features)
        switch route {
        case .cloud:
            if language { steps.append(.cloud) }
        case .custom:
            if speech { steps.append(.speech) }
            if language { steps.append(.llm) }
        case .launcherOnly:
            break
        }
        if !permissions(for: features).isEmpty { steps.append(.permissions) }
        if features.contains(.launcher) { steps.append(.fileSearch) }
        if !shortcutTargets(for: features).isEmpty { steps.append(.shortcuts) }
        let practice: Set<AppFeature> = route == .launcherOnly ? [.launcher, .ring] : [.voice, .launcher, .ring, .chat]
        if !features.isDisjoint(with: practice) { steps.append(.try) }
        steps.append(.recall)
        return steps
    }

    static func configuresLanguage(for features: Set<AppFeature>) -> Bool {
        !features.isDisjoint(with: [.voice, .chat, .translation])
    }

    static func permissions(for features: Set<AppFeature>) -> Set<SettingsPermission> {
        let applicable = features.reduce(into: Set<SettingsPermission>()) {
            $0.formUnion($1.requiredPermissions)
        }
        return features.contains(.launcher) ? applicable.union(AppFeature.fileIndex.requiredPermissions) : applicable
    }

    static func shortcutTargets(for features: Set<AppFeature>) -> [HotkeyTarget] {
        OnboardingShortcutsModel.targets.filter { FeatureAvailability.features(for: $0).isSubset(of: features) }
    }

    func pill(in steps: [Self]) -> String? {
        let numbered = steps.filter { $0 != .welcome }
        guard let index = numbered.firstIndex(of: self) else { return nil }
        return String(format: "%02d / %02d", index + 1, numbered.count)
    }
}
