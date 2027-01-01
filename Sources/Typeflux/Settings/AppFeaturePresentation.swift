import Foundation

extension AppFeature {
    static let topLevel: [Self] = [
        .voice, .launcher, .clipboard, .ring, .screenshot, .translation, .chat, .notes,
        .windowManagement, .systemMonitor
    ]

    static let settingsGroups: [[Self]] = [
        [.voice, .launcher, .fileIndex, .clipboard, .ring],
        [.screenshot, .translation],
        [.chat, .notes, .windowManagement, .systemMonitor]
    ]

    var title: String { L("features.\(rawValue).title") }
    var detail: String { L("features.\(rawValue).detail") }
    var disabledDetail: String { L("features.\(rawValue).disabled") }

    var symbol: String {
        switch self {
        case .voice: "waveform"
        case .launcher: "command"
        case .fileIndex: "doc.text.magnifyingglass"
        case .clipboard: "doc.on.clipboard"
        case .ring: RingSettingsPresentation.symbol
        case .screenshot: "camera.viewfinder"
        case .translation: "character.bubble"
        case .chat: "bubble.left.and.bubble.right"
        case .notes: "note.text"
        case .windowManagement: "macwindow"
        case .systemMonitor: "gauge.with.dots.needle.33percent"
        }
    }

    var separateProcess: FeatureRole? {
        roles.first { $0.processOwner == $0 }
    }

    var resourceLabels: [String] {
        var labels: [String] = []
        if separateProcess != nil { labels.append(L("features.resources.process")) }
        switch self {
        case .launcher, .fileIndex: labels.append(L("features.resources.index"))
        case .clipboard: labels.append(L("features.resources.clipboard"))
        default: break
        }
        for permission in [SettingsPermission.microphone, .screenRecording, .accessibility]
            where requiredPermissions.contains(permission) {
            labels.append(permission.title)
        }
        if !OnboardingStep.shortcutTargets(for: [self]).isEmpty || self == .windowManagement {
            labels.append(L("studio.section.hotkeys"))
        }
        return labels
    }
}
