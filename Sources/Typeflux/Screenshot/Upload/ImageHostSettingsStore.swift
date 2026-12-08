import Foundation

/// Keeps the image host settings in the shared defaults, so the screenshot process and the settings
/// process see the same hosts. Every read goes to the defaults: another process may have changed them.
final class ImageHostSettingsStore: @unchecked Sendable {
    static let defaultsKey = "screenshot.imageHosts.json"
    static let didChange = Notification.Name("ImageHostSettingsStore.didChange")

    private let defaults: UserDefaults
    private let key: String
    private let secrets: ImageHostSecretStoring

    init(defaults: UserDefaults, key: String = ImageHostSettingsStore.defaultsKey,
         secrets: ImageHostSecretStoring = KeychainImageHostSecretStore()) {
        self.defaults = defaults
        self.key = key
        self.secrets = secrets
    }

    var settings: ImageHostSettings {
        get {
            guard let data = defaults.data(forKey: key) else { return ImageHostSettings() }
            return (try? JSONDecoder().decode(ImageHostSettings.self, from: data)) ?? ImageHostSettings()
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: key)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    func update(_ change: (inout ImageHostSettings) -> Void) {
        var value = settings
        change(&value)
        settings = value
    }

    func secret(for id: UUID) -> String? { secrets.secret(for: id) }

    func setSecret(_ secret: String, for id: UUID) { secrets.setSecret(secret, for: id) }

    /// Removes the host together with its secret.
    func remove(_ id: UUID) {
        update { $0.remove(id) }
        secrets.deleteSecret(for: id)
    }
}

/// Where secret access keys are kept: never in the defaults, the export or the cloud sync.
protocol ImageHostSecretStoring: Sendable {
    func secret(for id: UUID) -> String?
    func setSecret(_ secret: String, for id: UUID)
    func deleteSecret(for id: UUID)
}

struct KeychainImageHostSecretStore: ImageHostSecretStoring {
    static func account(for id: UUID) -> String { "image-host-\(id.uuidString.lowercased())" }

    func secret(for id: UUID) -> String? {
        KeychainTokenStore.getKeychainValue(account: Self.account(for: id))
    }

    func setSecret(_ secret: String, for id: UUID) {
        KeychainTokenStore.setKeychainValue(secret, account: Self.account(for: id))
    }

    func deleteSecret(for id: UUID) {
        KeychainTokenStore.deleteKeychainItem(account: Self.account(for: id))
    }
}

/// Shows only the end of a secret: "••••••••3f9a".
enum ImageHostSecretMask {
    static func masked(_ secret: String) -> String {
        guard secret.count > 4 else { return String(repeating: "•", count: secret.count) }
        return String(repeating: "•", count: 8) + secret.suffix(4)
    }
}
