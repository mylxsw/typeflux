import Foundation

extension SettingsStore {
    static let featureRestorationOrderKey = "features.hotkeyRestorationOrder"

    var featureAvailability: FeatureAvailability { FeatureAvailability(defaults: defaults) }

    var fileIndexWorkEnabled: Bool {
        featureAvailability.isEnabled(.fileIndex) && askQuickFileSearchEnabled
    }

    func setFeatureEnabled(_ enabled: Bool, for feature: AppFeature) {
        setFeaturesEnabled([feature: enabled])
    }

    func setFeaturesEnabled(_ updates: [AppFeature: Bool]) {
        let previous = featureAvailability
        var next = previous
        for (feature, enabled) in updates { next.setEnabled(enabled, for: feature) }
        guard previous != next else { return }

        // A restored binding yields to any binding used while it was dormant.
        var order = defaults.stringArray(forKey: Self.featureRestorationOrderKey) ?? []
        let restored = AppFeature.allCases.filter { !previous.isEnabled($0) && next.isEnabled($0) }
        for feature in restored {
            order.removeAll { $0 == feature.rawValue }
            order.append(feature.rawValue)
        }
        if !restored.isEmpty { defaults.set(order, forKey: Self.featureRestorationOrderKey) }
        defaults.set(next.disabledIDs.sorted(), forKey: FeatureAvailability.disabledKey)
        defaults.set(next.isEnabled(.clipboard), forKey: FeatureAvailability.legacyClipboardKey)
        defaults.set(next.isEnabled(.windowManagement), forKey: FeatureAvailability.legacyWindowKey)
        if defaults === UserDefaults.standard, FeatureProcess.enabled { defaults.synchronize() }
        NotificationCenter.default.post(name: .featureAvailabilityDidChange, object: self)
        NotificationCenter.default.post(name: .hotkeySettingsDidChange, object: self)
    }
}

extension Notification.Name {
    static let featureAvailabilityDidChange = Notification.Name("SettingsStore.featureAvailabilityDidChange")
}
