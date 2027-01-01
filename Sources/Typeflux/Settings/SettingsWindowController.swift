import AppKit
import SwiftUI

private final class TransparentSettingsHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool {
        false
    }
}

@MainActor
final class SettingsWindowController: NSObject {
    static let shared = SettingsWindowController()

    var moduleRegistry: ModuleRegistry?
    var modelLibrary: AskModelLibrary?
    /// The clipboard history, for Launcher → Clipboard's data usage.
    var clipboardHistoryStore: ClipboardHistoryStore?
    /// The area the window has to fit when it opens; replaced by tests.
    var visibleScreenFrame: () -> NSRect? = { NSScreen.main?.visibleFrame }
    private var settingsStore: SettingsStore?
    private(set) var window: NSWindow?
    private var viewModel: StudioViewModel?
    private var moduleHealthModel: ModuleHealthSettingsModel?
    private var languageObserver: NSObjectProtocol?
    private var appearanceObserver: NSObjectProtocol?

    override init() {
        super.init()
        languageObserver = NotificationCenter.default.addObserver(
            forName: .appLanguageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.window?.title = L("window.voiceStudio")
            }
        }
        appearanceObserver = NotificationCenter.default.addObserver(
            forName: .appearanceModeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAppearance()
            }
        }
    }

    /// Switches the Settings section to one of its panes; the window must be shown.
    func requestSettingsPane(_ pane: AppSettingsPane) {
        guard FeatureProcess.owns(.settings) else {
            FeatureProcess.send(.init(destination: .settings, action: "settingsPane", payload: Data(pane.rawValue.utf8))); return
        }
        viewModel?.settingsPaneRequest = pane
    }

    func show(
        settingsStore: SettingsStore,
        historyStore: HistoryStore,
        initialSection: StudioSection = .settings,
        initialModelDomain: StudioModelDomain? = nil,
        launcherPane: LauncherSettingsPane? = nil,
        settingsPane: AppSettingsPane? = nil,
        modelManager: OllamaModelManaging = OllamaLocalModelManager(),
        localModelManager: LocalSTTModelManaging = LocalModelManager(),
        notificationService: LocalNotificationSending = NoopLocalNotificationService(),
        onRetryHistory: @escaping (HistoryRecord) -> Void = { _ in }
    ) {
        guard FeatureProcess.owns(.settings) else {
            let request = FeatureSettingsRequest(
                section: initialSection.rawValue, domain: initialModelDomain?.rawValue,
                pane: launcherPane?.rawValue, settingsPane: settingsPane?.rawValue
            )
            if let payload = try? JSONEncoder().encode(request) {
                FeatureProcess.send(.init(destination: .settings, action: "showSettings", payload: payload))
            }
            return
        }
        self.settingsStore = settingsStore

        Task { await AuthState.shared.refreshTokenIfNeeded() }

        if let window {
            if let launcherPane {
                viewModel?.navigate(toLauncherPane: launcherPane)
            } else {
                viewModel?.navigate(to: initialSection)
            }
            if let settingsPane { requestSettingsPane(settingsPane) }
            if let initialModelDomain { viewModel?.selectModelPageTab(ModelPageTab(domain: initialModelDomain)) }
            refreshAppearance()
            DockVisibilityController.shared.windowDidShow(window)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            AuthState.shared.refreshProfileIfNeeded()
            return
        }

        let viewModel = StudioViewModel(
            settingsStore: settingsStore,
            historyStore: historyStore,
            initialSection: initialSection,
            onRetryHistory: onRetryHistory,
            modelManager: modelManager,
            localModelManager: localModelManager,
            notificationService: notificationService,
            modelLibrary: modelLibrary
        )
        if let initialModelDomain { viewModel.selectModelPageTab(ModelPageTab(domain: initialModelDomain)) }
        AppLocalization.shared.setLanguage(viewModel.appLanguage)
        let moduleHealth = ModuleHealthSettingsModel(registry: moduleRegistry)
        moduleHealthModel = moduleHealth
        let view = StudioView(viewModel: viewModel, launcherPane: launcherPane ?? .basics,
                              settingsPane: settingsPane ?? .general, moduleHealth: moduleHealth)
        let window = SettingsImageWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: StudioTheme.Layout.settingsWindowWidth,
                height: StudioTheme.Layout.settingsWindowHeight
            ),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hosting = TransparentSettingsHostingView(rootView: SettingsImageContent(session: window.images, content: view))
        hosting.sizingOptions = []
        window.title = L("window.voiceStudio")
        window.center()
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "ai.gulu.app.typeflux.settings.toolbar")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        // A hosting view installed directly as contentView can update the window's size limits.
        let content = NSView(frame: NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size))
        hosting.frame = content.bounds
        hosting.autoresizingMask = [.width, .height]
        content.addSubview(hosting)
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.delegate = self
        var minimumWindowSize = NSSize(
            width: StudioTheme.Layout.settingsWindowMinWidth,
            height: StudioTheme.Layout.settingsWindowMinHeight
        )
        let visibleFrame = visibleScreenFrame()
        if let visibleFrame {
            minimumWindowSize = WindowScreenFitting.size(minimumWindowSize, within: visibleFrame)
        }
        window.minSize = minimumWindowSize
        window.contentMinSize = minimumWindowSize
        window.appearance = AppAppearance.nsAppearance(for: settingsStore.appearanceMode)
        if let visibleFrame {
            window.setFrame(WindowScreenFitting.frame(window.frame, within: visibleFrame), display: false)
        }

        self.viewModel = viewModel
        self.window = window
        DockVisibilityController.shared.windowDidShow(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        AuthState.shared.refreshProfileIfNeeded()
    }

    private func refreshAppearance() {
        guard let settingsStore else { return }
        window?.appearance = AppAppearance.nsAppearance(for: settingsStore.appearanceMode)
    }
}

extension SettingsWindowController: NSWindowDelegate {
    func windowWillClose(_: Notification) {
        moduleHealthModel?.stopObserving()
        moduleHealthModel = nil
        if let window {
            DockVisibilityController.shared.windowDidHide(window)
        }
        window = nil
        viewModel = nil
    }
}
