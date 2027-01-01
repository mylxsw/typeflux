import AppKit
import OSLog

@MainActor
final class AppCoordinator {
    let di = DIContainer()

    var statusBarController: StatusBarController?
    var workflowController: WorkflowController?
    var ringController: RingController?
    private var onboardingWindowController: OnboardingWindowController?
    private let terminationPreparation = TerminationPreparationLatch()
    private let cloudEndpointProbeScheduler = CloudEndpointProbeScheduler()
    private let asrPublicConfigRefreshScheduler = TypefluxASRPublicConfigRefreshScheduler()
    private var authAnalyticsObserver: NSObjectProtocol?
    private var authLogoutObserver: NSObjectProtocol?
    private var authSubscriptionObserver: NSObjectProtocol?
    private var permissionAnalyticsTimer: Timer?
    /// The Finder selection that the stitch keyword opens with.
    private let finderSelection = AskFinderSelectionReader()
    private lazy var helpWindowController = HelpWindowController.app(
        settings: di.settingsStore, ask: di.askConversationWindowController,
        openSettings: { destination in
            if let data = try? JSONEncoder().encode(destination) { FeatureProcess.send(.init(destination: .host, action: "helpSettings", payload: data)) }
        },
        openFeedback: { destination in
            if let data = try? JSONEncoder().encode(destination) { FeatureProcess.send(.init(destination: .host, action: "helpFeedback", payload: data)) }
        }
    )

    var featurePreferenceChanges: FeaturePreferenceChanges?
    var featureIdlePolicy = FeatureIdlePolicy()
    var featureIdleRequest: Task<Void, Never>?
    var featureStatusTimer: Timer?
    var featureQuickUpdate: Task<Void, Never>?
    var lastFeatureQuickProgress: FeatureQuickProgress?
    let featureVoiceOwner = FeatureVoiceOwner()
    let featureTranslations = FeatureTranslationBridge()
    let featureScreenshotForwarder = FeatureScreenshotForwarder()
    private var moduleStartup: Task<Void, Never>?
    private var clipboardWarmup: Task<Void, Never>?
    private var launcherWarmup: Task<Void, Never>?
    private var featureAvailabilityObserver: NSObjectProtocol?
    private var hostAvailability: FeatureAvailability?
    var featureModuleStartup: Task<Void, Never>?
    #if DEBUG
    var featureProbeDroppedHandoffCounts: [String: Int] = [:]
    #endif

    // swiftlint:disable:next function_body_length
    func start() {
        featurePreferenceChanges = FeaturePreferenceChanges(defaults: di.settingsStore.defaults)
        FeatureProcess.handle = { [weak self] command in
            guard let self else { throw FeatureRPC.Failure.unavailable }
            return try await self.handleFeatureCommand(command)
        }
        if FeatureProcess.enabled {
            featureModuleStartup = Task { [di] in
                await withTaskGroup(of: Void.self) { group in
                    for module in FeatureProcess.role.modules {
                        group.addTask { try? await di.moduleRegistry.start(module) }
                    }
                }
            }
            FeatureProcess.configure(api: AskConversationWindowController.makeAPI(settings: di.settingsStore, modelLibrary: di.modelLibrary), cache: di.conversationCache, preparation: FeatureProcess.role == .screenshot ? nil : featureModuleStartup)
            if FeatureProcess.role != .host {
                if [.voice, .chat, .screenshot].contains(FeatureProcess.role) {
                    cloudEndpointProbeScheduler.start()
                }
                if FeatureProcess.role == .voice { asrPublicConfigRefreshScheduler.start() }
                if FeatureProcess.role == .chat, !FeatureIsolationProbe.enabled {
                    Task { [di] in await di.mcpRegistry.connectAutoConnectServers() }
                }
                startFeature()
                return
            }
            FeatureShortcutHost.shared.start()
            featureStatusTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.publishFeatureStatus() }
            }
        }
        moduleStartup?.cancel()
        moduleStartup = Task { [weak self] in
            guard let self else { return }
            // Packaged helpers share the background process. Its first launch can
            // take longer than an individual image request on a cold system.
            if FeatureProcess.enabled, di.settingsStore.featureAvailability.isEnabled(.fileIndex) {
                _ = try? await FeatureProcess.route(.init(destination: .background, action: "ping"), timeout: .seconds(30))
            }
            guard !Task.isCancelled else { return }
            startHostFeatureWarmups()
        }
        // Keep Awake and Lock Keyboard live where the launcher runs.
        PowerControlsCoordinator.shared.start()
        di.analyticsReporter.reportFirstOpenIfNeeded()
        di.analyticsReporter.report(
            eventName: "app_launch",
            properties: ["launch_type": LaunchAtLoginManager.isEnabled ? "login_item" : "manual"]
        )
        di.permissionStatusAnalyticsMonitor.observeCurrentStatuses()
        permissionAnalyticsTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.di.permissionStatusAnalyticsMonitor.observeCurrentStatuses()
            }
        }
        authAnalyticsObserver = NotificationCenter.default.addObserver(
            forName: .authDidLogin,
            object: nil,
            queue: .main
        ) { [weak reporter = di.analyticsReporter] _ in
            reporter?.report(eventName: "app_login", properties: [:])
            Task {
                await CloudEndpointRegistry.shared.probeAll()
                await TypefluxOfficialASRRouteCache.shared.invalidate()
                if let token = await MainActor.run(body: {
                    AuthState.shared.canUseCloudASR ? AuthState.shared.accessToken : nil
                }) {
                    await TypefluxOfficialASRRouteCache.shared.prefetch(accessToken: token)
                }
            }
        }
        authLogoutObserver = NotificationCenter.default.addObserver(
            forName: .authDidLogout,
            object: nil,
            queue: .main
        ) { _ in
            Task {
                await CloudEndpointRegistry.shared.probeAll()
                await TypefluxOfficialASRRouteCache.shared.invalidate()
            }
        }
        authSubscriptionObserver = NotificationCenter.default.addObserver(
            forName: .authSubscriptionDidChange,
            object: nil,
            queue: .main
        ) { _ in
            Task {
                await TypefluxOfficialASRRouteCache.shared.invalidate()
                if let token = await MainActor.run(body: {
                    AuthState.shared.canUseCloudASR ? AuthState.shared.accessToken : nil
                }) {
                    await TypefluxOfficialASRRouteCache.shared.prefetch(accessToken: token)
                }
            }
        }
        let workflowController = makeWorkflowController()
        self.workflowController = workflowController
        workflowController.clipboardHistoryStore = di.clipboardHistoryStore
        workflowController.clipboardPanelPresenter = di.clipboardPanelController
        workflowController.clipboardContentActions = SystemClipboardContentActions(
            textRecognizer: di.imageTextRecognizer
        )
        if FeatureProcess.owns(.clipboard) { workflowController.enforceClipboardRetentionPolicy() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak workflowController] in
            guard let self, di.settingsStore.featureAvailability.isEnabled(.clipboard),
                  let model = workflowController?.historyPanelModel else { return }
            di.clipboardPanelController.prewarm(model)
        }
        let semanticSearch = SemanticFileSearchService.shared
        workflowController.onOpenImages = { [weak self] in self?.openImages($0) }
        workflowController.onForegroundActivityChanged = { [weak semanticSearch] busy in semanticSearch?.setForegroundBusy(busy) }
        if let ask = di.askConversationWindowController {
            ask.model.semanticSearch = semanticSearch
            workflowController.onAskRequested = { [weak self] in self?.openSelectionQuestion() }
            let voice = ask.model.voiceInput
            configureComposerRecording(voice, workflow: workflowController)
            workflowController.composerVoiceInput = voice
            ask.model.recordingIsActive = { [weak workflowController] in workflowController?.isRecording ?? false }
            let monitor = ask.model.systemMonitorWindow
            monitor.openInLauncher = { [weak model = ask.model] focus in model?.openSystemMonitorInLauncher(focus: focus) }
            // The monitor window comes back when it was open at quit.
            DispatchQueue.main.async { [weak self] in
                guard let self, di.settingsStore.featureAvailability.isEnabled(.systemMonitor) else { return }
                monitor.restoreIfNeeded()
            }
        } else {
            workflowController.onAskRequested = {
                let alert = NSAlert()
                alert.messageText = L("ask.cache.failed")
                alert.runModal()
            }
        }

        let screenshotCoordinator = di.screenshotCoordinator
        let screenRecordingCoordinator = di.screenRecordingSessions
        screenshotCoordinator.isRecordingActive = { [weak screenRecordingCoordinator] in
            screenRecordingCoordinator?.isCaptureActive ?? false
        }
        screenshotCoordinator.onRecordingRequested = { [weak screenRecordingCoordinator] format, region in
            screenRecordingCoordinator?.show(format: format, region: region)
        }
        di.hotkeyService.onScreenshotRequested = { [weak screenshotCoordinator] in
            if FeatureProcess.enabled { FeatureProcess.send(FeatureScreenshotRequest(mode: .region, followUp: nil).command) }
            else { screenshotCoordinator?.start(mode: .region) }
        }
        if let model = di.askConversationWindowController?.model {
            model.onStartScreenshot = { [weak screenshotCoordinator] mode, followUp in
                if FeatureProcess.enabled { FeatureProcess.send(FeatureScreenshotRequest(mode: mode, followUp: followUp).command) }
                else { screenshotCoordinator?.start(mode: mode, followUp: followUp) }
            }
            model.onOpenImages = { [weak self] stitch in
                guard let self else { return }
                guard stitch else {
                    let urls = AskImageEditPlugin().latestClipboardImage().map { [$0] } ?? []
                    openImages(FeatureScreenshotOpenRequest(urls: urls, intent: .edit, fromClipboard: true))
                    return
                }
                // Stitching opens with the images selected in Finder, or with the panel's own picker
                // when nothing is selected or Finder cannot be asked.
                let finderSelection = finderSelection
                Task { [weak self] in
                    guard let request = await finderSelection.stitchRequest() else { return }
                    self?.openImages(request)
                }
            }
            model.screenshotTextRecognizer = TiledImageTextRecognizer(base: di.imageTextRecognizer)
            model.onTranslateScreenshot = { [weak self] image in self?.di.translationPanel.openScreenshot(image) }
            model.onMoveTranslationToPanel = { [weak self, weak model] session, close in
                guard let self, di.translationPanel.moveFromLauncher(session, closeLauncher: close) else { return false }
                // A new launcher run must not reset the fanout now owned by the panel.
                model?.translationFanout = di.translationEngines.makeSession()
                if let model { model.plugins.replacePlugins(model.makeLauncherPlugins()) }
                return true
            }
            // Text and questions stay in the launcher; translation opens its panel.
            di.translationPanel.otherScreenshotHandler = model
        }
        screenshotCoordinator.followUpHandler = di.translationPanel
        di.translationPanelModel.onModels = { [weak self] in
            guard let self else { return }
            SettingsWindowController.shared.show(settingsStore: di.settingsStore, historyStore: di.historyStore,
                initialSection: .models, initialModelDomain: .llm, modelManager: di.ollamaModelManager, localModelManager: di.localModelManager)
        }
        di.translationPanelModel.onSettings = { [weak self] in
            guard let self else { return }
            SettingsWindowController.shared.show(settingsStore: di.settingsStore, historyStore: di.historyStore,
                initialSection: .launcher, launcherPane: .translation,
                modelManager: di.ollamaModelManager, localModelManager: di.localModelManager)
        }

        di.hotkeyService.onShortcutRequested = { [weak self, weak screenshotCoordinator] target in
            self?.handleShortcut(target, screenshotCoordinator: screenshotCoordinator)
        }
        di.hotkeyService.onShortcutReleased = { [weak self] target in
            if target == .action(.ring) { self?.ringController?.pressEnded() }
        }
        di.hotkeyService.onShortcutCancelled = { [weak self] target in
            if target == .action(.ring) { self?.ringController?.cancelPress() }
        }
        applyHostFeatureAvailability()
        featureAvailabilityObserver = NotificationCenter.default.addObserver(
            forName: .featureAvailabilityDidChange, object: di.settingsStore, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyHostFeatureAvailability() }
        }

        statusBarController = StatusBarController(
            appState: di.appState,
            settingsStore: di.settingsStore,
            historyStore: di.historyStore,
            audioDeviceManager: di.audioDeviceManager,
            modelManager: di.ollamaModelManager,
            localModelManager: di.localModelManager,
            notificationService: di.notificationService,
            onRetryHistory: { [weak self] record in
                self?.workflowController?.retry(record: record)
            },
            onOpenOnboarding: { [weak self] in
                self?.showOnboarding()
            },
            onOpenHelp: { [weak self] in self?.showHelp(query: "") },
            onOpenAskConversations: { [weak self] in
                self?.di.askConversationWindowController?.showConversation()
            },
            onScreenshot: { [weak screenshotCoordinator] in
                if FeatureProcess.enabled { FeatureProcess.send(FeatureScreenshotRequest(mode: .region, followUp: nil).command) }
            else { screenshotCoordinator?.start(mode: .region) }
            },
            onScreenshotText: { [weak screenshotCoordinator] in
                if FeatureProcess.enabled { FeatureProcess.send(FeatureScreenshotRequest(mode: .region, followUp: .recognizeText).command) }
                else { screenshotCoordinator?.start(mode: .region, followUp: .recognizeText) }
            },
            onScreenRecording: { [weak screenRecordingCoordinator] in
                if FeatureProcess.enabled { FeatureProcess.send(.init(destination: .screenshot, action: "screenRecording")) }
                else { screenRecordingCoordinator?.show() }
            },
            onOpenTool: { [weak self] in self?.openToolboxFeature($0) },
            onArrangeWindow: { [weak self] action in
                self?.di.windowManager.performShortcut(action, pid: WindowManager.frontmostPID)
            },
            onOpenRing: { [weak self] in self?.ringController?.openFromMenu() },
            pinnedScreenshots: { [weak screenshotCoordinator] in
                FeatureProcess.enabled ? (FeatureActivityMirror.shared.pins, FeatureActivityMirror.shared.clickThroughPins) : (screenshotCoordinator?.pins.pinCount ?? 0, screenshotCoordinator?.pins.clickThroughCount ?? 0)
            },
            onRestorePinnedScreenshots: { [weak screenshotCoordinator] in
                if FeatureProcess.enabled { FeatureProcess.send(.init(destination: .screenshot, action: "restorePins")) }
                else { screenshotCoordinator?.pins.restoreMouse() }
            },
            onClosePinnedScreenshots: { [weak screenshotCoordinator] in
                if FeatureProcess.enabled { FeatureProcess.send(.init(destination: .screenshot, action: "closePins")) }
                else { screenshotCoordinator?.pins.closeAll() }
            },
            activityCenter: di.backgroundActivityCenter
        )
        di.backgroundActivityCenter.onOpen = { [weak self] route in self?.openBackgroundActivity(route) }
        statusBarController?.start()
        di.askConversationWindowController?.model.onOpenHelp = { [weak self] query in
            self?.showHelp(query: query)
        }
        di.askConversationWindowController?.model.onOpenSettings = { [weak self] section in
            self?.statusBarController?.showSettings(section: section)
        }
        di.askConversationWindowController?.model.onOpenFeedback = { [weak self] in
            self?.statusBarController?.showFeedback(.direct)
        }
        self.workflowController?.start(backgroundWarmup: FeatureProcess.owns(.voice))
        // Link the bundled SenseVoice copy before triggering the auto-model
        // download service: triggerIfNeeded() reads preparedModelInfo to decide
        // whether the local-first fallback route is available, so the record
        // must already exist.
        di.bundledModelAutoSetup.applyIfNeeded()
        if di.settingsStore.isOnboardingCompleted,
           di.settingsStore.featureAvailability.isEnabled(.voice), !di.settingsStore.onboardingSpeechDeferred {
            di.autoModelDownloadService.triggerIfNeeded()
        }
        AutoUpdater.shared.startAutoCheck(settingsStore: di.settingsStore)
        UsageStatsStore.shared.backfillIfNeeded(from: di.historyStore) { [weak self] in
            guard let self else { return }
            di.usageDailySummaryReporter.reportIfNeeded(snapshot: .current(from: UsageStatsStore.shared))
        }
        cloudEndpointProbeScheduler.start()
        asrPublicConfigRefreshScheduler.start()
        Task {
            await AuthState.shared.refreshTokenIfNeeded()
            if let token = await MainActor.run(body: {
                AuthState.shared.canUseCloudASR ? AuthState.shared.accessToken : nil
            }) {
                await TypefluxOfficialASRRouteCache.shared.prefetch(accessToken: token)
            }
        }

        if !di.settingsStore.isOnboardingCompleted {
            presentOnboarding()
        } else {
            presentPermissionGuidanceIfNeeded()
        }
    }

    private func applyHostFeatureAvailability() {
        let next = di.settingsStore.featureAvailability
        let previous = hostAvailability
        guard next != previous else { return }
        hostAvailability = next

        if next.isEnabled(.clipboard) {
            di.clipboardMonitor.start()
        } else {
            di.clipboardMonitor.stop()
            if previous?.isEnabled(.clipboard) == true { di.clipboardPanelController.dismiss() }
            clipboardWarmup?.cancel()
            clipboardWarmup = nil
        }

        if next.isEnabled(.ring) {
            if ringController == nil { startRing(screenshotCoordinator: di.screenshotCoordinator) }
        } else {
            ringController?.reload()
            ringController = nil
        }

        if next.isEnabled(.translation), previous?.isEnabled(.translation) != true {
            DispatchQueue.main.async { [weak self] in
                guard let self, hostAvailability?.isEnabled(.translation) == true else { return }
                di.translationPanelController.prewarm()
            }
        } else if !next.isEnabled(.translation), previous?.isEnabled(.translation) == true {
            di.translationPanelController.hide()
        }

        if !next.isEnabled(.systemMonitor), previous?.isEnabled(.systemMonitor) == true {
            SystemMonitorWindowController.shared.close()
        }

        if !next.isEnabled(.launcher) {
            launcherWarmup?.cancel()
            launcherWarmup = nil
            if previous?.isEnabled(.launcher) == true { di.existingAskConversationWindowController?.dismissLauncher() }
        }

        if previous != nil { startHostFeatureWarmups() }
    }

    private func startHostFeatureWarmups() {
        let availability = di.settingsStore.featureAvailability
        if availability.isEnabled(.clipboard), clipboardWarmup == nil {
            clipboardWarmup = Task { [weak self] in await self?.prewarmClipboardHistoryWhenReady() }
        }
        if availability.isEnabled(.launcher), launcherWarmup == nil {
            launcherWarmup = Task { [weak self] in await self?.prewarmLauncherWhenReady() }
        }
    }

    private func stopHostFeatureWarmups() {
        clipboardWarmup?.cancel()
        launcherWarmup?.cancel()
        clipboardWarmup = nil
        launcherWarmup = nil
        if let featureAvailabilityObserver { NotificationCenter.default.removeObserver(featureAvailabilityObserver) }
        featureAvailabilityObserver = nil
        hostAvailability = nil
    }

    private func prewarmClipboardHistoryWhenReady() async {
        guard FeatureProcess.owns(.clipboard) else { return }
        try? await di.moduleRegistry.start(.clipboardThumbnails)
        guard !Task.isCancelled else { return }
        await di.moduleRegistry.registrations.first { $0.id == .clipboardThumbnails }?.health.forEachReadyGeneration {
            ClipboardThumbnailRecovery.shared.becameReady()
            self.workflowController?.prewarmHistoryPanelSnapshot()
        }
    }

    private func prewarmLauncherWhenReady() async {
        guard FeatureProcess.owns(.launcher) else { return }
        try? await di.moduleRegistry.start(.mediaPreviews)
        guard !Task.isCancelled else { return }
        di.askConversationWindowController?.prewarmLauncher()
        await prewarmFileIndexIfEnabled()
        // Submissions from a retired helper generation are deliberately discarded.
        // Re-read the current installed-app list when its replacement is ready.
        guard let health = di.moduleRegistry.registrations.first(where: { $0.id == .mediaPreviews })?.health,
              let stream = try? health.observe() else { return }
        var readyGeneration: UUID?
        for await snapshot in stream {
            guard !Task.isCancelled else { return }
            guard let model = di.askConversationWindowController?.model else { continue }
            let needsAttention = snapshot.state == .degraded || snapshot.state == .circuitOpen
            if model.previewServiceNeedsAttention != needsAttention { model.previewServiceNeedsAttention = needsAttention }
            if snapshot.state == .ready, snapshot.generation != readyGeneration {
                readyGeneration = snapshot.generation
                model.launcherIconCache.previewServiceBecameReady()
                model.prepareLauncherAppIcons()
            }
        }
    }

    private func prewarmFileIndexIfEnabled() async {
        guard di.settingsStore.featureAvailability.isEnabled(.fileIndex) else { return }
        if FeatureProcess.enabled {
            SemanticFileSearchService.shared.start()
        } else {
            await SemanticFileSearchService.shared.startForApplication(using: di.moduleRegistry)
        }
    }

    func makeWorkflowController() -> WorkflowController {
        let settingsStore = di.settingsStore
        let localModelManager = di.localModelManager
        return WorkflowController(
            appState: di.appState,
            settingsStore: settingsStore,
            hotkeyService: di.hotkeyService,
            audioRecorder: di.audioRecorder,
            sttRouter: di.sttRouter,
            llmService: di.llmService,
            llmAgentService: di.llmAgentService,
            textInjector: di.textInjector,
            clipboard: di.clipboard,
            historyStore: di.historyStore,
            mcpRegistry: di.mcpRegistry,
            overlayController: di.overlayController,
            askAnswerWindowController: di.askAnswerWindowController,
            soundEffectPlayer: di.soundEffectPlayer,
            liveTranscriptionPreviewer: LiveTranscriptionPreviewer(
                settingsStore: settingsStore,
                localBackendFactory: {
                    LocalModelLivePreviewBackend(
                        transcriberFactory: {
                            if settingsStore.sttProvider == .typefluxOfficial {
                                return self.di.autoModelDownloadService.makeTranscriberIfReady()
                                    ?? UnavailableTranscriber(providerName: "Typeflux Cloud local optimization model")
                            }
                            return LocalModelTranscriber(
                                settingsStore: settingsStore,
                                modelManager: localModelManager
                            )
                        }
                    )
                },
                openAIBackendFactory: { OpenAIRealtimePreviewBackend(settingsStore: settingsStore) },
                appleBackendFactory: { AppleSpeechPreviewBackend() },
                canUseCloudASR: {
                    await MainActor.run { AuthState.shared.canUseCloudASR }
                }
            ),
            localModelManager: localModelManager,
            notificationService: di.notificationService,
            outputPostProcessor: di.outputPostProcessor,
            analyticsReporter: di.analyticsReporter
        )
    }

    private func openBackgroundActivity(_ route: BackgroundActivity.Route) {
        switch route {
        case .speechModels:
            statusBarController?.showSpeechModels()
        case .contentSearchSettings:
            statusBarController?.showLauncherSettings(.search)
        case let .conversation(id):
            di.askConversationWindowController?.model.openConversationFromLauncher(id)
        }
    }

    var hasScreenRecording: Bool { di.screenRecordingSessions.isBusy }

    func finishScreenRecordingForTermination() async {
        await di.screenRecordingSessions.prepareForTermination()
    }

    @discardableResult
    /// Stops feature processes and drains work before quitting. Succeeds at most once; later calls
    /// return immediately.
    func prepareForTermination() async -> Bool {
        await terminationPreparation.run { [weak self] in
            await self?.performPrepareForTermination() ?? true
        }
    }

    private func performPrepareForTermination() async -> Bool {
        FeatureProcess.preventWarmup()
        if FeatureProcess.owns(.host), FeatureProcess.enabled { try? FeatureShortcutHost.shared.handle(.init(destination: .shortcuts, action: "stop")) }
        let model = di.existingAskConversationWindowController?.model
        let draftsSaved = await model?.flushFeatureDrafts()
        if model?.voiceInput.isOccupied == true || draftsSaved == false {
            Logger(subsystem: "ai.gulu.app.typeflux", category: "Shutdown").error("Host save check refused: voiceBusy=\(model?.voiceInput.isOccupied == true), draftsSaved=\(draftsSaved != false)")
            if FeatureProcess.owns(.host), FeatureProcess.enabled { try? FeatureShortcutHost.shared.handle(.init(destination: .shortcuts, action: "start")) }
            return false
        }
        await model?.shutdownCommandJobs()
        if FeatureProcess.role == .host, await FeatureProcess.supervisor?.shutdown() == false {
            try? FeatureShortcutHost.shared.handle(.init(destination: .shortcuts, action: "start"))
            return false
        }
        featureStatusTimer?.invalidate(); featureStatusTimer = nil
        featureQuickUpdate?.cancel(); featureQuickUpdate = nil
        featureModuleStartup?.cancel()
        await featureVoiceOwner.cancel()
        await di.existingAskConversationWindowController?.model.shutdownCommandJobs()
        await di.existingAskConversationWindowController?.model.discardTemporaryConversationForTermination()
        workflowController?.clipboardAction.preventNewWork()
        di.existingAskConversationWindowController?.model.clipboardAction.preventNewWork()
        moduleStartup?.cancel()
        moduleStartup = nil
        stopHostFeatureWarmups()
        di.moduleRegistry.preventNewWork()
        di.nativeSystemCommands.preventNewWork()
        di.localInferenceWorkers.preventNewWork()
        di.mediaWorkers.preventNewWork()
        di.mediaPreviewWorkers.preventNewWork()
        di.clipboardThumbnailWorkers.preventNewWork()
        di.clipboardPlaybackWorkers.preventNewWork()
        di.frameRegistrationWorkers.preventNewWork()
        di.textRecognitionWorkers.preventNewWork()
        di.clipboardOCRWorkers.preventNewWork()
        di.clipboardMetadataWorkers.preventNewWork()
        di.recordingExportWorkers.preventNewWork()
        di.recordingTimelineWorkers.preventNewWork()
        await di.nativeSystemCommands.shutdown()
        await di.localInferenceWorkers.shutdown()
        await di.mediaWorkers.shutdown()
        await di.mediaPreviewWorkers.shutdown()
        await di.clipboardThumbnailWorkers.shutdown()
        await di.clipboardPlaybackWorkers.shutdown()
        await di.frameRegistrationWorkers.shutdown()
        await di.textRecognitionWorkers.shutdown()
        await di.clipboardOCRWorkers.shutdown()
        await di.clipboardMetadataWorkers.shutdown()
        await di.recordingExportWorkers.shutdown()
        await di.recordingTimelineWorkers.shutdown()
        await di.moduleRegistry.shutdown()
        await di.mcpRegistry.shutdown()
        if FeatureProcess.owns(.host) { await PowerControlsCoordinator.shared.keepAwake.stopForTermination() }
        return true
    }

    func stop() {
        PowerControlsCoordinator.shared.stop()
        featureStatusTimer?.invalidate(); featureStatusTimer = nil
        featureQuickUpdate?.cancel(); featureQuickUpdate = nil
        featureModuleStartup?.cancel()
        workflowController?.clipboardAction.preventNewWork()
        di.existingAskConversationWindowController?.model.clipboardAction.preventNewWork()
        moduleStartup?.cancel()
        moduleStartup = nil
        stopHostFeatureWarmups()
        di.moduleRegistry.preventNewWork()
        di.nativeSystemCommands.preventNewWork()
        di.localInferenceWorkers.preventNewWork()
        di.mediaWorkers.preventNewWork()
        di.mediaPreviewWorkers.preventNewWork()
        di.clipboardThumbnailWorkers.preventNewWork()
        di.clipboardPlaybackWorkers.preventNewWork()
        di.frameRegistrationWorkers.preventNewWork()
        di.textRecognitionWorkers.preventNewWork()
        di.clipboardOCRWorkers.preventNewWork()
        di.clipboardMetadataWorkers.preventNewWork()
        di.recordingExportWorkers.preventNewWork()
        di.recordingTimelineWorkers.preventNewWork()
        Task { [di] in await di.moduleRegistry.shutdown() }
        if let authAnalyticsObserver { NotificationCenter.default.removeObserver(authAnalyticsObserver) }
        if let authLogoutObserver { NotificationCenter.default.removeObserver(authLogoutObserver) }
        if let authSubscriptionObserver { NotificationCenter.default.removeObserver(authSubscriptionObserver) }
        authAnalyticsObserver = nil
        authLogoutObserver = nil
        authSubscriptionObserver = nil
        permissionAnalyticsTimer?.invalidate()
        permissionAnalyticsTimer = nil
        cloudEndpointProbeScheduler.stop()
        asrPublicConfigRefreshScheduler.stop()
        Task { await TypefluxOfficialASRRouteCache.shared.invalidate() }
        di.clipboardMonitor.stop()
        workflowController?.stop()
        statusBarController?.stop()
    }

    /// A feature or keyword shortcut from Settings → Shortcuts.
    func handleShortcut(_ target: HotkeyTarget, screenshotCoordinator: ScreenshotCoordinator?) {
        let availability = di.settingsStore.featureAvailability
        guard FeatureAvailability.features(for: target).allSatisfy(availability.isEnabled) else { return }
        let destination = FeatureHotkeyEvent.destination(for: target)
        if !FeatureProcess.owns(destination), let data = try? JSONEncoder().encode(FeatureHotkeyEvent(name: "onShortcutRequested", target: target)) {
            FeatureProcess.send(.init(destination: destination, action: "hotkey", payload: data)); return
        }
        switch target {
        case .builtIn:
            break
        case let .window(action):
            di.windowManager.performShortcut(action, pid: WindowManager.frontmostPID)
        case .action(.openChat):
            di.askConversationWindowController?.showConversation()
        case .action(.screenshotText):
            screenshotCoordinator?.start(mode: .region, followUp: .recognizeText)
        case .action(.translate):
            di.translationPanel.toggleSelection()
        case .action(.screenshotTranslation):
            screenshotCoordinator?.start(mode: .region, followUp: .translate)
        case .action(.openNotes):
            AskNotesWindowController.shared.show()
        case .action(.openWordBook):
            AskWordBookWindowController.shared.show()
        case .action(.openStudio):
            SettingsWindowController.shared.show(settingsStore: di.settingsStore, historyStore: di.historyStore,
                initialSection: .home, modelManager: di.ollamaModelManager, localModelManager: di.localModelManager,
                notificationService: di.notificationService,
                onRetryHistory: { [weak self] in self?.workflowController?.retry(record: $0) })
        case .action(.openHelp):
            showHelp(query: "")
        case .action(.ring):
            ringController?.pressBegan()
        case let .keyword(id):
            guard let hotkey = di.settingsStore.keywordHotkeys.first(where: { $0.id == id }), hotkey.enabled,
                  let model = di.askConversationWindowController?.model else { return }
            workflowController?.cancelRecording()
            model.runKeywordShortcut(hotkey)
        }
    }

    private func openToolboxFeature(_ feature: AppFeature) {
        if feature == .launcher {
            openSelectionQuestion()
            return
        }
        guard di.settingsStore.featureAvailability.isEnabled(feature) else { return }
        switch feature {
        case .clipboard:
            workflowController?.handleHistoryPickerRequested()
        case .translation:
            di.translationPanel.toggleSelection()
        case .voice:
            runRingFeature(.dictation, screenshotCoordinator: nil)
        case .systemMonitor:
            SystemMonitorWindowController.shared.show()
        default:
            break
        }
    }

    private func openSelectionQuestion() {
        guard let controller = di.askConversationWindowController else { return }
        switch di.settingsStore.featureAvailability.questionDestination {
        case .launcher:
            controller.toggleLauncher()
        case .chat:
            let request = controller.model.makeLauncherSelectionRequest()
            Task { await controller.model.openChatForSelection(request) }
        default:
            break
        }
    }

    func startRing(screenshotCoordinator: ScreenshotCoordinator) {
        let executor = RingActionExecutor(environment: LiveRingSystemEnvironment())
        executor.handlers = RingActionExecutor.Handlers(
            feature: { [weak self, weak screenshotCoordinator] feature in
                self?.runRingFeature(feature, screenshotCoordinator: screenshotCoordinator)
            },
            keyword: { [weak self] hotkey in
                guard let model = self?.di.askConversationWindowController?.model else { return }
                self?.workflowController?.cancelRecording()
                model.runKeywordShortcut(hotkey)
            }
        )
        executor.onFailure = { [weak overlay = di.overlayController] message in overlay?.showNotice(message: message) }
        let controller = RingController(settingsStore: di.settingsStore, menu: OpieRingMenu(soundEffectPlayer: di.soundEffectPlayer), executor: executor)
        controller.onNoAvailableActions = { [weak self] in
            self?.di.overlayController.showNotice(message: L("ring.noAvailableActions"), action: .init(
                title: L("features.manage"), isRetry: false, handler: { [weak self] in
                    self?.statusBarController?.showAppSettings(.features)
                }
            ))
        }
        controller.analytics = FeatureUsageAnalytics(reporter: di.analyticsReporter)
        controller.isRecordingActive = { [weak self] in self?.workflowController?.isRecording ?? false }
        ringController = controller
    }

    /// The ring's Typeflux features use the same entry points as their shortcuts.
    private func runRingFeature(_ feature: RingFeature, screenshotCoordinator: ScreenshotCoordinator?) {
        guard di.settingsStore.featureAvailability.permitsRingAction(.feature(feature), keywords: []) else { return }
        if let action = feature.shortcutAction {
            return handleShortcut(.action(action), screenshotCoordinator: screenshotCoordinator)
        }
        switch feature {
        case .dictation:
            if !FeatureProcess.owns(.voice) { FeatureProcess.send(.init(destination: .voice, action: "dictation")); return }
            workflowController?.handlePressBegan(intent: .dictation, startLocked: true)
        case .ask:
            di.askConversationWindowController?.toggleLauncher()
        case .screenshot:
            if FeatureProcess.enabled { FeatureProcess.send(FeatureScreenshotRequest(mode: .region, followUp: nil).command) }
            else { screenshotCoordinator?.start(mode: .region) }
        case .clipboard:
            workflowController?.handleHistoryPickerRequested()
        case .persona:
            if !FeatureProcess.owns(.voice) { FeatureProcess.send(.init(destination: .voice, action: "persona")); return }
            workflowController?.handlePersonaPickerRequested()
        default:
            break
        }
    }

    /// Opens the usage guide window, closing the launcher it may have come from.
    /// Image files to edit or stitch, from Finder, the clipboard or the launcher; handled in the screenshot process.
    func openImages(_ request: FeatureScreenshotOpenRequest) {
        if FeatureProcess.enabled {
            FeatureProcess.send(request.command)
        } else {
            di.screenshotCoordinator.open(request)
        }
    }

    func showHelp(query: String) {
        if !FeatureProcess.owns(.help) { FeatureProcess.send(.init(destination: .help, action: "help", payload: Data(query.utf8))); return }
        if FeatureProcess.enabled { FeatureProcess.send(.init(destination: .launcher, action: "hideLauncher")) }
        else { di.askConversationWindowController?.dismissLauncher() }
        helpWindowController.show(query: query)
    }

    private func presentOnboarding(resume: Bool = false) {
        let controller = OnboardingWindowController()
        onboardingWindowController = controller
        controller.show(
            settingsStore: di.settingsStore,
            historyStore: di.historyStore,
            resume: resume,
            localModelManager: di.localModelManager,
            analyticsReporter: di.analyticsReporter,
            permissionStatusAnalyticsMonitor: di.permissionStatusAnalyticsMonitor
        ) { [weak self] in
            self?.onboardingWindowController = nil
            if let self, di.settingsStore.featureAvailability.isEnabled(.voice),
               !di.settingsStore.onboardingSpeechDeferred {
                di.autoModelDownloadService.triggerIfNeeded()
            }
        }
    }

    func showOnboarding() {
        // Reset the flag so the onboarding starts fresh from step 1
        let resume = di.settingsStore.onboardingSpeechDeferred || di.settingsStore.onboardingAIDeferred
            || di.settingsStore.onboardingPermissionsDeferred
        di.settingsStore.isOnboardingCompleted = false
        if let existing = onboardingWindowController {
            existing.bringToFront()
            return
        }
        presentOnboarding(resume: resume)
    }

    private func presentPermissionGuidanceIfNeeded() {
        let missingSnapshots = PrivacyGuard.missingRequiredSnapshots(settingsStore: di.settingsStore).filter {
            !di.settingsStore.onboardingSpeechDeferred || $0.id == .accessibility
        }
        guard !missingSnapshots.isEmpty else {
            return
        }

        SettingsWindowController.shared.show(
            settingsStore: di.settingsStore,
            historyStore: di.historyStore,
            initialSection: .settings,
            modelManager: di.ollamaModelManager,
            localModelManager: di.localModelManager,
            notificationService: di.notificationService,
            onRetryHistory: { [weak self] record in
                self?.workflowController?.retry(record: record)
            }
        )
    }
}
