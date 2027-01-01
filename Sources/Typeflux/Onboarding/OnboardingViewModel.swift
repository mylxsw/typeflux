import AppKit
import Combine
import Foundation
import SwiftUI

/// Service setup precedes permissions and practice. Skips are explicit and resumable.
@MainActor
// swiftlint:disable:next type_body_length
final class OnboardingViewModel: ObservableObject {
    typealias Step = OnboardingStep

    enum ExternalKeyboardShortcutReplacement: String, CaseIterable, Equatable {
        case rightCommand
        case rightOption

        var activationHotkey: HotkeyBinding {
            switch self {
            case .rightCommand: .rightCommandActivation
            case .rightOption: .rightOptionActivation
            }
        }

        var askHotkey: HotkeyBinding {
            switch self {
            case .rightCommand: .rightCommandAsk
            case .rightOption: .rightOptionAsk
            }
        }
    }

    lazy var routeModel = OnboardingRouteModel(session: self)
    lazy var cloudModel = OnboardingCloudModel(session: self)
    lazy var speechModel = OnboardingSpeechModel(session: self)
    lazy var llmModel = OnboardingLLMModel(session: self)
    lazy var permissionsModel = OnboardingPermissionsModel(session: self)
    lazy var shortcutsModel = OnboardingShortcutsModel(session: self)
    lazy var tryModel = OnboardingTryModel(session: self)
    var pageSubscriptions = Set<AnyCancellable>()

    @Published var currentStep: Step = .welcome
    @Published var stepDirection: Int = 1 // 1 = forward, -1 = backward
    @Published var appLanguage: AppLanguage
    /// What the user dictated into the practice box.
    @Published var voicePracticeSucceeded = false
    @Published var voicePracticeText = ""
    @Published var selectedFeatures: Set<AppFeature>
    @Published var serviceRoute: ServiceRoute = .cloud
    @Published var skipConfirmation: SkipTarget?
    @Published var fileSearchChoice: OnboardingFileSearchChoice
    @Published var fileSearchFolders: [String]
    @Published var speechSkipped = false
    @Published var aiSkipped = false
    @Published var setupRevision = 0
    var setupObservers: [NSObjectProtocol] = []
    var historyStore: HistoryStore?
    var voicePracticeBeganAt: Date?
    let modelLibrary: AskModelLibrary
    let authState: AuthState

    // Permissions
    @Published var permissions: [PrivacyGuard.PermissionSnapshot] = []
    @Published var requestingPermissions: Set<PrivacyGuard.PermissionID> = []

    // Globe key (🌐) macOS keyboard setting and the external keyboard fallback
    @Published var isGlobeKeyReady: Bool = true
    @Published private(set) var auxiliaryHotkey: HotkeyBinding?
    @Published var shortcutReplacementConflict = false
    @Published private(set) var activationHotkey: HotkeyBinding
    @Published private(set) var askHotkey: HotkeyBinding?
    @Published private(set) var externalKeyboardShortcutReplacement: ExternalKeyboardShortcutReplacement?
    @Published var showShortcutReplacementAppliedAlert = false

    let settingsStore: SettingsStore
    private let globeKeyReader: GlobeKeyPreferenceReading
    let localModelManager: (any LocalSTTModelManaging)?
    private let analyticsReporter: AnalyticsEventReporting
    private let permissionStatusAnalyticsMonitor: PermissionStatusAnalyticsMonitor?
    private let onboardingStartedAt: Date
    private let now: () -> Date
    private var didReportTerminalEvent = false
    let onComplete: () -> Void

    init(
        settingsStore: SettingsStore,
        authState: AuthState? = nil,
        modelLibrary: AskModelLibrary? = nil,
        globeKeyReader: GlobeKeyPreferenceReading = SystemGlobeKeyPreferenceReader(),
        localModelManager: (any LocalSTTModelManaging)? = nil,
        analyticsReporter: AnalyticsEventReporting = NoopAnalyticsEventReporter.shared,
        permissionStatusAnalyticsMonitor: PermissionStatusAnalyticsMonitor? = nil,
        now: @escaping () -> Date = { Date() },
        onComplete: @escaping () -> Void
    ) {
        self.settingsStore = settingsStore
        self.authState = authState ?? .shared
        self.modelLibrary = modelLibrary ?? AskModelLibrary(defaults: settingsStore.defaults)

        self.globeKeyReader = globeKeyReader
        self.localModelManager = localModelManager
        self.analyticsReporter = analyticsReporter
        self.permissionStatusAnalyticsMonitor = permissionStatusAnalyticsMonitor
        self.now = now
        onboardingStartedAt = now()
        self.onComplete = onComplete

        selectedFeatures = Set(AppFeature.topLevel.filter(settingsStore.featureAvailability.isEnabled))
        appLanguage = settingsStore.appLanguage
        fileSearchChoice = OnboardingFileSearchChoice(settings: settingsStore)
        fileSearchFolders = settingsStore.askLauncherSearchSettings.fileRoots
        permissions = PrivacyGuard.snapshots()
        isGlobeKeyReady = globeKeyReader.isReadyForHotkey
        let storedActivationHotkey = settingsStore.activationHotkey ?? .defaultActivation
        let storedAskHotkey = settingsStore.askHotkey
        auxiliaryHotkey = settingsStore.auxiliaryHotkey
        activationHotkey = storedActivationHotkey
        askHotkey = storedAskHotkey
        externalKeyboardShortcutReplacement = Self.detectExternalKeyboardShortcutReplacement(
            activationHotkey: storedActivationHotkey,
            askHotkey: storedAskHotkey
        )
        observePageModels()
        setupObservers.append(SettingsChangeObserver.observe { [weak self] in self?.refreshSetup() })
        for name in [Notification.Name.localModelDownloadProgressDidChange, .authDidLogin, .historyStoreDidChange] {
            setupObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshSetup() }
            })
        }
    }

    deinit {
        setupObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Saves deferred setup without recording completion or triggering the callback.
    /// Closing early must leave onboarding pending for the next launch.
    func skipWithoutAnimation() {
        reportAbandonedIfNeeded()
        saveModelDeferrals()
        settingsStore.onboardingPermissionsDeferred = settingsStore.onboardingPermissionsDeferred
            || !allRequiredPermissionsGranted
        if selectedFeatures.contains(.voice), !aiSkipped, languageConfigured {
            settingsStore.applyDefaultPersonaIfLLMConfigured()
        }
        settingsStore.isOnboardingCompleted = false
    }

    // MARK: - Practice

    var didPracticeVoice: Bool {
        voicePracticeSucceeded
    }

    // MARK: - Permissions

    var requiredPermissionIDs: [PrivacyGuard.PermissionID] {
        permissionsModel.required.compactMap(\.corePermission)
    }

    var missingPermissionCount: Int {
        requiredPermissionIDs.filter { id in !(permissions.first { $0.id == id }?.isGranted ?? false) }.count
    }

    var allRequiredPermissionsGranted: Bool {
        missingPermissionCount == 0
    }

    /// Voice input cannot start while macOS keeps 🌐 for itself, unless another key replaces it.
    var needsGlobeKeySetup: Bool {
        selectedFeatures.contains(.voice) && !speechSkipped && speechConfigured && !voiceHotkeyReady
    }

    func refreshPermissions() {
        permissions = PrivacyGuard.snapshots()
    }

    func requestPermission(_ id: PrivacyGuard.PermissionID) {
        guard !requestingPermissions.contains(id) else { return }
        requestingPermissions.insert(id)
        // In-app system dialogs take focus away; reactivate once they are dismissed.
        let willShowInAppDialog = PrivacyGuard.willShowInAppDialog(for: id)
        Task {
            await PrivacyGuard.requestPermission(id)
            refreshPermissions()
            permissionStatusAnalyticsMonitor?.observe(permissions)
            requestingPermissions.remove(id)
            if willShowInAppDialog {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    // MARK: - Language

    func setLanguage(_ language: AppLanguage) {
        appLanguage = language
        settingsStore.appLanguage = language
        AppLocalization.shared.setLanguage(language)
    }

    // MARK: - Shortcuts

    /// The keys the welcome screen shows for each verb, read from the user's settings.
    var launcherHotkey: HotkeyBinding? {
        settingsStore.askHotkey
    }

    var ringHotkey: HotkeyBinding? {
        settingsStore.actionHotkeys[.ring]
    }

    func refreshGlobeKeyState() {
        auxiliaryHotkey = settingsStore.auxiliaryHotkey
        isGlobeKeyReady = globeKeyReader.isReadyForHotkey
    }

    func useExternalKeyboardShortcutReplacement(_ replacement: ExternalKeyboardShortcutReplacement) {
        guard updateAuxiliaryForReplacement(
            activation: replacement.activationHotkey, ask: replacement.askHotkey
        ) else { return }
        activationHotkey = replacement.activationHotkey
        if selectedFeatures.contains(.launcher) { askHotkey = replacement.askHotkey }
        externalKeyboardShortcutReplacement = replacement
        settingsStore.activationHotkey = replacement.activationHotkey
        if selectedFeatures.contains(.launcher) { settingsStore.askHotkey = replacement.askHotkey }
        showShortcutReplacementAppliedAlert = true
    }

    func restoreDefaultFNShortcuts() {
        guard updateAuxiliaryForReplacement(activation: .defaultActivation, ask: .defaultAsk) else { return }
        activationHotkey = .defaultActivation
        if selectedFeatures.contains(.launcher) { askHotkey = .defaultAsk }
        externalKeyboardShortcutReplacement = nil
        settingsStore.activationHotkey = .defaultActivation
        if selectedFeatures.contains(.launcher) { settingsStore.askHotkey = .defaultAsk }
        showShortcutReplacementAppliedAlert = true
    }

    private func updateAuxiliaryForReplacement(activation: HotkeyBinding, ask: HotkeyBinding) -> Bool {
        let previous = settingsStore.auxiliaryHotkey
        let standardBindings = [63, 54, 61].map { HotkeyBinding.auxiliaryChord(baseKeyCode: $0) }
        let followsPreset = previous.map { value in standardBindings.contains { $0.conflicts(with: value) } } ?? false
        let next = followsPreset ? HotkeyBinding.auxiliaryChord(baseKeyCode: activation.keyCode) : previous
        var replacements: [HotkeyTarget: HotkeyBinding] = [.builtIn(.activation): activation]
        replacements[.builtIn(.auxiliary)] = next
        if selectedFeatures.contains(.launcher) { replacements[.builtIn(.ask)] = ask }
        let retained = settingsStore.hotkeyAssignments.filter { target, _ in
            target != .builtIn(.auxiliary) && replacements[target] == nil
        }
        let assignments = retained.merging(replacements) { _, replacement in replacement }
        let conflicts = replacements.contains { target, binding in
            HotkeyConflictChecker.check(binding, for: target, among: assignments).problem != nil
        }
        guard !conflicts else {
            shortcutReplacementConflict = true
            return false
        }
        settingsStore.auxiliaryHotkey = next
        auxiliaryHotkey = next
        return true
    }

    static let keyboardSystemSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
    )!

    func openKeyboardSystemSettings() {
        NSWorkspace.shared.open(Self.keyboardSystemSettingsURL)
    }

    // MARK: - Completion

    func complete() {
        guard !didReportTerminalEvent else { return }
        didReportTerminalEvent = true
        let duration = max(0, Int(now().timeIntervalSince(onboardingStartedAt)))
        analyticsReporter.report(
            eventName: "onboarding_completed",
            properties: [
                "duration_seconds": "\(duration)",
                "missing_permissions": "\(missingPermissionCount)",
                "practiced_voice": "\(didPracticeVoice)",
                "route": serviceRoute.rawValue
            ]
        )
        if selectedFeatures.contains(.voice), !aiSkipped, languageConfigured {
            settingsStore.applyDefaultPersonaIfLLMConfigured()
        }
        saveModelDeferrals()
        if !visibleSteps.contains(.permissions) { settingsStore.onboardingPermissionsDeferred = false }
        settingsStore.applyNewUserClipboardDefaults()
        settingsStore.isOnboardingCompleted = true
        onComplete()
    }

    private func saveModelDeferrals() {
        settingsStore.onboardingSpeechDeferred = selectedFeatures.contains(.voice)
            && (speechSkipped || !speechConfigured)
        settingsStore.onboardingAIDeferred = Step.configuresLanguage(for: selectedFeatures)
            && (aiSkipped || !languageConfigured)
    }

    func reportCurrentStepCompleted(skipped: Bool) {
        analyticsReporter.report(
            eventName: "onboarding_step_completed",
            properties: ["step": currentStep.analyticsName, "skipped": "\(skipped)",
                         "route": serviceRoute.rawValue]
        )
    }

    private func reportAbandonedIfNeeded() {
        guard !didReportTerminalEvent else { return }
        didReportTerminalEvent = true
        analyticsReporter.report(
            eventName: "onboarding_abandoned",
            properties: ["last_step": currentStep.analyticsName]
        )
    }

    private static func detectExternalKeyboardShortcutReplacement(
        activationHotkey: HotkeyBinding,
        askHotkey: HotkeyBinding?
    ) -> ExternalKeyboardShortcutReplacement? {
        ExternalKeyboardShortcutReplacement.allCases.first { replacement in
            activationHotkey.signature == replacement.activationHotkey.signature
                && askHotkey?.signature == replacement.askHotkey.signature
        }
    }
}
