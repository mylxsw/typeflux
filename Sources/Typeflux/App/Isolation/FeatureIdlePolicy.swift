import Foundation

struct FeatureIdlePolicy {
    private var idleSince: TimeInterval?
    mutating func shouldRetire(role: FeatureRole, blocked: Bool, uptime: TimeInterval,
                               needsCaptureRecovery: Bool = false) -> Bool {
        let timeout: TimeInterval
        switch role {
        case .chat: timeout = 120
        case .background: timeout = 180
        // Screenshot pixels and editor views are released on dismissal. Keep the
        // prewarmed window owner ready for the next global shortcut.
        case .screenshot:
            idleSince = nil
            return needsCaptureRecovery && !blocked
        default: idleSince = nil; return false
        }
        if blocked {
            idleSince = nil; return false
        }
        guard let idleSince else { idleSince = uptime; return false }
        return uptime >= idleSince && uptime - idleSince >= timeout
    }
}

/// An explicit disable drains an idle owner immediately. Routine reclamation
/// keeps its existing grace periods and screenshot recovery requirement.
enum FeatureRetirementReason: String, Equatable, Sendable {
    case idle, disabled

    init(payload: Data) throws {
        if payload.isEmpty { self = .idle; return }
        guard let value = String(bytes: payload, encoding: .utf8), let reason = Self(rawValue: value) else {
            throw FeatureRPC.Failure.invalidMessage
        }
        self = reason
    }

    var payload: Data { self == .idle ? Data() : Data(rawValue.utf8) }

    func matchesAvailability(_ available: Bool) -> Bool {
        self == .idle || !available
    }

    func allowsRetirement(
        role: FeatureRole, available: Bool, blocked: Bool, needsCaptureRecovery: Bool = false
    ) -> Bool {
        guard FeatureRole.retirableRoles.contains(role), !blocked, matchesAvailability(available) else { return false }
        if self == .disabled { return true }
        switch role {
        case .chat, .background: return true
        case .screenshot: return needsCaptureRecovery
        default: return false
        }
    }
}
