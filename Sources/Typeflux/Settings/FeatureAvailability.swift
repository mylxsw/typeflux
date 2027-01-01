import Foundation

enum AppFeature: String, CaseIterable, Codable, Sendable {
    case launcher, fileIndex, voice, clipboard, screenshot, translation, ring, chat
    case notes, windowManagement, systemMonitor

    var roles: [FeatureRole] {
        switch self {
        case .launcher: [.launcher]
        case .fileIndex: [.background]
        case .voice: [.voice]
        case .clipboard: [.clipboard]
        case .screenshot: [.screenshot]
        case .translation: [.translation]
        case .ring: [.ring]
        case .chat: [.chat]
        case .notes: [.notes, .wordBook]
        case .windowManagement: []
        case .systemMonitor: [.monitor]
        }
    }

    var requiredPermissions: Set<SettingsPermission> {
        switch self {
        case .voice: [.microphone, .accessibility]
        case .launcher, .ring, .windowManagement: [.accessibility]
        case .chat: [.microphone]
        case .screenshot: [.screenRecording]
        case .fileIndex: [.fullDiskAccess]
        case .clipboard, .translation, .notes, .systemMonitor: []
        }
    }

    var dependencies: Set<AppFeature> {
        self == .fileIndex ? [.launcher] : []
    }
}

struct FeatureAvailability: Equatable, Sendable {
    static let disabledKey = "features.disabled"
    static let legacyClipboardKey = "clipboard.historyEnabled"
    static let legacyWindowKey = "windowManagement.enabled"

    var disabledFeatures: Set<AppFeature> { Set(disabledIDs.compactMap(AppFeature.init(rawValue:))) }
    // Keep unrecognized IDs when an older build changes another feature.
    private(set) var disabledIDs: Set<String>

    init(disabledFeatures: Set<AppFeature> = []) {
        disabledIDs = Set(disabledFeatures.map(\.rawValue))
    }

    init(defaults: UserDefaults) {
        if let saved = defaults.stringArray(forKey: Self.disabledKey) {
            disabledIDs = Set(saved)
        } else {
            disabledIDs = []
            if defaults.object(forKey: Self.legacyClipboardKey) as? Bool == false { disable(.clipboard) }
            if defaults.object(forKey: Self.legacyWindowKey) as? Bool == false { disable(.windowManagement) }
        }
    }

    mutating func setEnabled(_ enabled: Bool, for feature: AppFeature) {
        if enabled { disabledIDs.remove(feature.rawValue) } else { disable(feature) }
    }

    private mutating func disable(_ feature: AppFeature) {
        disabledIDs.insert(feature.rawValue)
    }

    func isEnabled(_ feature: AppFeature) -> Bool {
        !disabledIDs.contains(feature.rawValue) && feature.dependencies.allSatisfy(isEnabled)
    }

    func isRoleAvailable(_ role: FeatureRole) -> Bool {
        AppFeature.allCases.allSatisfy { !$0.roles.contains(role) || isEnabled($0) }
    }

    /// The background owner also runs media jobs for other features.
    func permits(_ command: FeatureCommand) -> Bool {
        if command.destination == .background, command.action.hasPrefix("media.") { return true }
        guard isRoleAvailable(command.destination) else { return false }
        if command.action == "hotkey",
           let event = try? JSONDecoder().decode(FeatureHotkeyEvent.self, from: command.payload),
           let target = event.target {
            return Self.features(for: target).allSatisfy(isEnabled)
        }
        return true
    }

    func effectiveHotkeyTargets(
        _ targets: some Sequence<HotkeyTarget>,
        keywordFeatures: [UUID: Set<AppFeature>],
        ringUsable: Bool
    ) -> Set<HotkeyTarget> {
        Set(targets.filter { target in
            (target != .action(.ring) || ringUsable)
                && Self.features(for: target, keywordFeatures: keywordFeatures).allSatisfy(isEnabled)
        })
    }

    static func features(for target: HotkeyTarget, keywordFeatures: [UUID: Set<AppFeature>] = [:]) -> Set<AppFeature> {
        switch target {
        case let .builtIn(key): [key.feature]
        case let .action(action): action.features
        case .window: [.windowManagement]
        case let .keyword(id):
            (keywordFeatures[id] ?? []).union([.launcher])
        }
    }

    private static let keywordOwners: [String: AppFeature] = [
        AskFileSearchPlugin.id: .fileIndex,
        AskSemanticFileSearchPlugin.id: .fileIndex,
        AskClipboardPlugin.id: .clipboard,
        AskScreenshotTextPlugin.id: .screenshot,
        AskScreenshotPlugin.id: .screenshot,
        AskTranslatePlugin.id: .translation,
        AskOpenChatPlugin.id: .chat,
        AskNotesPlugin.id: .notes,
        AskNoteCapturePlugin.id: .notes,
        AskSystemMonitorPlugin.id: .systemMonitor
    ]

    static func features(for hotkey: KeywordHotkey, resolved: AskKeyword?) -> Set<AppFeature> {
        if hotkey.pluginID == AskTranslatePlugin.id, let resolved, AskTranslatePlugin.opensWordBook(resolved.options) {
            return [.launcher, .notes]
        }
        if hotkey.pluginID == AskScreenshotPlugin.id,
           resolved?.options[ScreenshotFollowUp.option] == ScreenshotFollowUp.translate.rawValue {
            return [.launcher, .screenshot, .translation]
        }
        return keywordOwners[hotkey.pluginID].map { [.launcher, $0] } ?? [.launcher]
    }
}

private extension BuiltInHotkey {
    var feature: AppFeature {
        switch self {
        case .activation, .auxiliary, .persona: .voice
        case .ask: .launcher
        case .history: .clipboard
        case .screenshot: .screenshot
        }
    }
}

private extension AppHotkeyAction {
    var features: Set<AppFeature> {
        switch self {
        case .screenshotText: [.screenshot]
        case .screenshotTranslation: [.screenshot, .translation]
        case .translate: [.translation]
        case .openChat: [.chat]
        case .ring: [.ring]
        case .openNotes, .openWordBook: [.notes]
        case .openStudio, .openHelp: []
        }
    }
}
