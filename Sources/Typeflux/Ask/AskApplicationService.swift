import Combine
import Foundation

/// One production API graph for all windows. In particular, a fallback workflow
/// assistant must not cache a second engine or create another account sync loop.
@MainActor
final class AskApplicationService {
    nonisolated static let shared = AskApplicationService()
    private var imageAuth: AnyCancellable?
    private var imageAuthTask: Task<Void, Never>?
    private var instance: AskApplicationAPI?

    // Construction is inert; resolving or mutating the API remains main-actor isolated.
    nonisolated init() {}

    func bindImageRecovery(_ device: AskDeviceAPI) {
        let auth = AuthState.shared
        let names: [Notification.Name] = [.authDidLogin, .authDidLogout, .authTokenDidRefresh]
        let sessionChanges = Publishers.MergeMany(names.map {
            NotificationCenter.default.publisher(for: $0, object: auth).map { _ in () }
        })
        let profileChanges = auth.$userProfile.map { $0?.id }.removeDuplicates().dropFirst().map { _ in () }
        imageAuth = sessionChanges.merge(with: profileChanges).sink { [weak self, weak device] _ in
            Task { @MainActor in
                if let device { self?.updateImageAccount(device) }
            }
        }
        updateImageAccount(device)
    }

    private func updateImageAccount(_ device: AskDeviceAPI) {
        imageAuthTask?.cancel()
        let token = AuthState.shared.accessToken
        imageAuthTask = Task { await device.imageAccountDidChange(token: token) }
    }

    func resolve(create: () -> AskApplicationAPI) -> AskApplicationAPI {
        if let instance { return instance }
        let value = create()
        instance = value
        return value
    }
}
