import AppKit
import Foundation

/// An image host the editor's upload menu offers.
struct ScreenshotUploadTarget: Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let provider: ImageHostProvider
    let isDefault: Bool

    /// The hosts in Settings order, the default one marked.
    static func targets(from settings: ImageHostSettings) -> [ScreenshotUploadTarget] {
        let defaultID = settings.defaultHost?.id
        return settings.hosts.map {
            ScreenshotUploadTarget(id: $0.id, name: $0.displayName, provider: $0.provider, isDefault: $0.id == defaultID)
        }
    }
}

/// What the editor asks before it uploads.
enum ScreenshotUploadPrompt: Equatable {
    /// No host is set up yet: offer to add one.
    case noHost
    /// The region still shows sensitive text without a mosaic.
    case sensitive(count: Int, hostID: UUID?)
}

/// The editor side of uploading, shared by the region overlay and the long image editor: the host menu,
/// the questions asked before an upload, and the keys for both.
struct ScreenshotUploadFlow: Equatable {
    enum Step: Equatable {
        case none
        /// Mosaic the uncovered findings first when `redact`, then upload to `hostID` (nil: the default).
        case upload(hostID: UUID?, redact: Bool)
        case openSettings
    }

    static let keyU: UInt16 = 32
    static let digitKeyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    static let escape: UInt16 = 53
    static let returnKeys: Set<UInt16> = [36, 76]

    var showsMenu = false
    var prompt: ScreenshotUploadPrompt?

    var isActive: Bool { showsMenu || prompt != nil }

    /// U, the upload button or a menu row.
    mutating func request(_ hostID: UUID?, targets: [ScreenshotUploadTarget], uncovered: Int) -> Step {
        showsMenu = false
        if targets.isEmpty {
            prompt = .noHost
            return .none
        }
        if let hostID, !targets.contains(where: { $0.id == hostID }) { return .none }
        if uncovered > 0 {
            prompt = .sensitive(count: uncovered, hostID: hostID)
            return .none
        }
        prompt = nil
        return .upload(hostID: hostID, redact: false)
    }

    /// The sensitive-information question was answered.
    mutating func confirm(redact: Bool) -> Step {
        guard case let .sensitive(_, hostID) = prompt else { return .none }
        prompt = nil
        return .upload(hostID: hostID, redact: redact)
    }

    mutating func toggleMenu(targets: [ScreenshotUploadTarget]) {
        prompt = nil
        if targets.isEmpty {
            showsMenu = false
            prompt = .noHost
        } else {
            showsMenu.toggle()
        }
    }

    mutating func dismiss() {
        showsMenu = false
        prompt = nil
    }

    mutating func openSettings() -> Step {
        dismiss()
        return .openSettings
    }

    /// Keys while the editor is open: U uploads, ⇧U opens the menu, 1–9 pick from it, esc closes it,
    /// ↩ answers the sensitive-information question with "mosaic all and upload".
    /// - Returns: nil when the key is not about uploading.
    mutating func handleKey(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags, targets: [ScreenshotUploadTarget],
                            uncovered: Int) -> Step? {
        let chord = modifiers.intersection([.command, .option, .control, .shift])
        if showsMenu, chord.isEmpty, let index = Self.digitKeyCodes.firstIndex(of: keyCode) {
            guard targets.indices.contains(index) else { return Step.none }
            return request(targets[index].id, targets: targets, uncovered: uncovered)
        }
        if isActive, keyCode == Self.escape {
            dismiss()
            return Step.none
        }
        if case .sensitive = prompt, chord.isEmpty, Self.returnKeys.contains(keyCode) {
            return confirm(redact: true)
        }
        if prompt == .noHost, chord.isEmpty, Self.returnKeys.contains(keyCode) {
            return openSettings()
        }
        guard keyCode == Self.keyU else { return nil }
        if chord == .shift {
            toggleMenu(targets: targets)
            return Step.none
        }
        guard chord.isEmpty else { return nil }
        return request(nil, targets: targets, uncovered: uncovered)
    }
}

extension ScreenshotSensitiveInfoController {
    /// Findings inside the region that no mosaic covers yet.
    func uncoveredCount(in crop: CGRect?) -> Int {
        guard hasFindings else { return 0 }
        let current = annotations()
        return suggestions.visibleItems(in: crop).filter { !suggestions.isApplied($0.id, in: current) }.count
    }
}
