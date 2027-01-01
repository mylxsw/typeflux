import Foundation

enum FeatureProcessState: String, Equatable, Sendable {
    case disabled, standby, starting, running, reclaimed, retiring, failed, shared

    static func resolve(role: FeatureRole, enabled: Bool, live: Bool, ready: Bool,
                        retiring: Bool, lastStop: Self?) -> Self {
        guard live else { return enabled ? lastStop ?? .standby : .disabled }
        if retiring { return .retiring }
        if !enabled { return role == .background ? .shared : .retiring }
        return ready ? .running : .starting
    }
}

struct FeatureProcessDiagnostic: Equatable, Sendable {
    let role: FeatureRole
    let state: FeatureProcessState
    let resource: FeatureResourceSnapshot?
}
