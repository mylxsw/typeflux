import Foundation
import os

@MainActor
final class DIContainer {
    let appState = AppStateStore()
    let settingsStore = SettingsStore()
    let modelLibrary: AskModelLibrary
    let audioDeviceManager = AudioDeviceManager()

    // These must be initialized immediately, not lazily
    let hotkeyService: HotkeyService
    let audioRecorder: AudioRecorder
    let overlayController: OverlayController
    let askAnswerWindowController: AskAnswerWindowController
    let soundEffectPlayer: SoundEffectPlayer
    let clipboard: ClipboardService
    let textInjector: AXTextInjector
    let historyStore: HistoryStore
    let clipboardHistoryStore: ClipboardHistoryStore
    let moduleRegistry: ModuleRegistry
    let mediaModules: MediaExtractionModules
    let nativeSystemModule: NativeSystemModule
    let whisperInferenceModule: WhisperInferenceModule
    let semanticReaderModules: SemanticReaderModules
    let semanticModelModules: SemanticModelModules
    let fileIndexModule: FileIndexModule
    let playbackModule: PlaybackModule
    let nativeSystemCommands = NativeSystemWorker.shared
    let mediaWorkers = MediaWorker.shared
    let mediaPreviewWorkers = MediaWorker.previews
    let clipboardThumbnailWorkers = MediaWorker.clipboardThumbnails
    let clipboardPlaybackWorkers = ClipboardPlaybackPool.shared
    let frameRegistrationWorkers = MediaWorker.frameRegistration
    let textRecognitionWorkers = MediaWorker.textRecognition
    let clipboardOCRWorkers = MediaWorker.clipboardOCR
    let clipboardMetadataWorkers = MediaWorker.clipboardMetadata
    let recordingExportWorkers = MediaWorker.recordingExport
    let recordingTimelineWorkers = MediaWorker.recordingTimeline
    let localInferenceWorkers = WhisperWorkerPool.shared
    let noteStore: RecoveringAskNoteStore
    let wordBookStore: RecoveringAskWordBookStore
    let conversationCache: any AskCaching
    let clipboardMonitor: ClipboardMonitor
    let clipboardPanelController: ClipboardPanelController
    let llmService: LLMService
    let llmAgentService: LLMAgentService
    let sttRouter: STTRouter
    let notificationService: LocalNotificationSending
    let ollamaModelManager: OllamaLocalModelManager
    let ollamaPullActivity: OllamaPullActivitySource
    let localModelManager: LocalModelManager
    let bundledModelAutoSetup: BundledModelAutoSetup
    let autoModelDownloadService: AutoModelDownloadService
    let analyticsReporter: AnalyticsEventReporting
    let permissionStatusAnalyticsMonitor: PermissionStatusAnalyticsMonitor
    let usageDailySummaryReporter: UsageDailySummaryReporter
    let mcpRegistry: MCPRegistry
    let cloudLoginSyncCoordinator: CloudLoginSyncCoordinator?
    let cloudDataSyncCoordinator: CloudDataSyncCoordinator?
    let outputPostProcessor: OutputPostProcessing
    let screenCapturePermission: any ScreenCapturePermissionProviding
    let screenCapture: any ScreenCapturing
    let imageTextRecognizer: any ImageTextRecognizing = VisionImageTextRecognizer()
    let screenshotOutput: any ScreenshotOutputting = ScreenshotOutput()
    /// Suggests mosaics over phone numbers, card numbers and the like, read on this Mac.
    lazy var sensitiveInfoScanner: any ScreenshotSensitiveInfoScanning = VisionSensitiveInfoScanner(
        recognizer: TiledImageTextRecognizer(base: imageTextRecognizer)
    )
    lazy var screenRecordingSessions: ScreenRecordingSessionController = {
        let sessions = ScreenRecordingSessionController(settings: settingsStore) { [unowned self] in
            let coordinator = ScreenRecordingCoordinator(
                permission: screenCapturePermission,
                capture: screenCapture,
                defaults: settingsStore.defaults,
                saveDirectory: { [settingsStore] in settingsStore.screenshotSaveDirectory },
                analytics: FeatureUsageAnalytics(reporter: analyticsReporter)
            )
            coordinator.onPublished = Self.screenCaptureHistoryWriter(clipboardMonitor)
            return coordinator
        }
        sessions.isOtherCaptureActive = { [weak self] in self?.screenshotCoordinator.state != .idle }
        return sessions
    }()

    static func screenCaptureHistoryWriter(_ monitor: ClipboardMonitor) -> (URL) -> Void {
        let source = ClipboardSource(bundleID: Bundle.main.bundleIdentifier, appName: "Typeflux")
        return { url in monitor.recordScreenCapture(url, source: source) }
    }

    /// Image hosts for screenshot uploads; the secrets are in the Keychain.
    lazy var imageHostSettings = ImageHostSettingsStore(defaults: settingsStore.defaults)
    lazy var imageHostUploads: ImageHostUploadService = {
        let source = ClipboardSource(bundleID: Bundle.main.bundleIdentifier, appName: "Typeflux")
        let service = ImageHostUploadService(
            settings: imageHostSettings,
            recordClipboard: { [clipboardMonitor] job, upload in
                clipboardMonitor.recordUpload(job.png, pixelWidth: job.pixelWidth, pixelHeight: job.pixelHeight,
                                              upload: upload, source: source)
            },
            saveLocally: { [settingsStore, screenshotOutput] png, date in
                try screenshotOutput.save(png, in: settingsStore.screenshotSaveDirectory, date: date)
            }
        )
        service.onOpenSettings = { [weak self] in self?.openImageHostSettings() }
        return service
    }()
    lazy var screenshotUploadToasts = ScreenshotUploadToastController(service: imageHostUploads)

    /// Launcher › Screenshots & Recording, where the image hosts are.
    func openImageHostSettings() {
        SettingsWindowController.shared.show(settingsStore: settingsStore, historyStore: historyStore,
                                             initialSection: .launcher, launcherPane: .capture)
    }

    lazy var screenshotCoordinator: ScreenshotCoordinator = { [settingsStore, sensitiveInfoScanner] in
        // One store, so a style picked in the region editor is there in the long image editor too.
        let toolStyles = ScreenshotToolStyleStore(defaults: settingsStore.defaults)
        let hostSettings = imageHostSettings
        let uploadTargets = { ScreenshotUploadTarget.targets(from: hostSettings.settings) }
        let overlay = ScreenshotOverlayController(textMeasurer: VisionTextHeightMeasurer(),
                                                  sensitiveScanner: sensitiveInfoScanner, toolStyles: toolStyles,
                                                  analytics: FeatureUsageAnalytics(reporter: analyticsReporter))
        overlay.uploadTargets = uploadTargets
        let longImageEditor = ScreenshotLongImageEditorController(
            textMeasurer: VisionTextHeightMeasurer(), sensitiveScanner: sensitiveInfoScanner, toolStyles: toolStyles,
            analytics: FeatureUsageAnalytics(reporter: analyticsReporter)
        )
        longImageEditor.uploadTargets = uploadTargets
        let toast = ScreenshotToastController()
        let coordinator = ScreenshotCoordinator(
            capture: screenCapture,
            permission: screenCapturePermission,
            overlay: overlay,
            permissionGuide: ScreenshotPermissionGuideController(),
            toast: toast,
            output: screenshotOutput,
            saveDirectory: { settingsStore.screenshotSaveDirectory },
            relaunch: { ScreenshotAppRelauncher.relaunch() },
            longImageEditor: longImageEditor,
            stitch: makeStitchPanel(toolStyles: toolStyles, uploadTargets: uploadTargets),
            makeScrollCapture: ScreenshotCoordinator.scrollCapture(for:)
        )
        coordinator.analytics = FeatureUsageAnalytics(reporter: analyticsReporter)
        coordinator.onSavedWithoutCopy = Self.screenCaptureHistoryWriter(clipboardMonitor)
        coordinator.onUpload = { [unowned self] png, hostID, completion in
            _ = screenshotUploadToasts
            let size = PNGPixelSize(png)
            imageHostUploads.upload(png, pixelWidth: size?.width ?? 0, pixelHeight: size?.height ?? 0,
                                    to: hostID, completion: completion)
        }
        coordinator.onOpenImageHostSettings = { [unowned self] in openImageHostSettings() }
        // "Edit" in the saved notice opens the new file in the editor.
        toast.onEdit = { [weak coordinator] url in
            coordinator?.open(FeatureScreenshotOpenRequest(urls: [url], intent: .edit))
        }
        return coordinator
    }()

    lazy var translationEngines = AskTranslationEngineFactory(settings: settingsStore, textProcessing: llmService)
    lazy var translationPanelModel: AskTranslationPanelModel = {
        let settings = settingsStore
        let factory = translationEngines
        let plugin = AskTranslatePlugin(onDevice: factory.engine(for: .device), ai: nil,
            wordBook: askConversationWindowController?.model.wordBook?.store,
            serviceSettings: { settings.askTranslationSettings }, fanout: factory.makeSession(),
            engines: { factory.engine(for: $0) }, serviceName: { factory.name(for: $0) },
            secondLanguage: { settings.askTranslationSecondLanguage ?? AskTranslationLanguages.defaultSecond(for: $0) })
        let model = AskTranslationPanelModel(settings: settings, plugin: plugin, copy: { [clipboard] in clipboard.write(text: $0) })
        model.analytics = FeatureUsageAnalytics(reporter: analyticsReporter)
        model.onSpeak = { AskSpeaker.shared.speak($0, language: $1) }
        model.onWordBook = { AskWordBookWindowController.shared.show(selecting: $0) }
        return model
    }()
    lazy var translationPanelController = AskTranslationPanelController(model: translationPanelModel)
    lazy var translationPanel = AskTranslationPanelCoordinator(model: translationPanelModel,
        controller: translationPanelController, injector: textInjector,
        recognizer: TiledImageTextRecognizer(base: imageTextRecognizer))

    lazy var windowManager: any WindowManaging = WindowManager(settings: settingsStore) { [weak overlayController] in
        overlayController?.showNotice(message: L("window.permission"), action: .init(
            title: L("permission.action.openSettings"), isRetry: false, style: .text
        ) {
            PrivacyGuard.openSettingsForPermissions([.accessibility])
        })
    }

    private var initializedAskController = false
    var existingAskConversationWindowController: AskConversationWindowController? {
        initializedAskController ? askConversationWindowController : nil
    }
    lazy var askConversationWindowController: AskConversationWindowController? = {
        initializedAskController = true
        do {
            let controller = try AskConversationWindowController(
                settings: settingsStore,
                injector: textInjector,
                registry: mcpRegistry,
                modelLibrary: modelLibrary,
                llmService: llmService,
                translationEngines: translationEngines,
                screenCapture: screenCapture,
                screenCapturePermission: screenCapturePermission,
                clipboardHistoryStore: clipboardHistoryStore,
                filePreviewLoader: AskFilePreviewLoader(),
                conversationCache: conversationCache,
                wordBookStore: wordBookStore, noteStore: noteStore, analyticsReporter: analyticsReporter
            )
            controller.model.windowManager = windowManager
            return controller
        } catch {
            ErrorLogStore.shared
                .log("Ask conversation storage could not be initialized: \(error.localizedDescription)"); return nil
        }
    }()

    /// Background work shown in the menu bar: model downloads, indexing and agent runs.
    lazy var backgroundActivityCenter: BackgroundActivityCenter = {
        let center = BackgroundActivityCenter(settings: settingsStore, notifications: notificationService)
        center.register(SpeechModelDownloadActivitySource())
        center.register(TerminalSessionCenter.shared)
        center.register(ollamaPullActivity)
        center.register(FileIndexActivitySource())
        center.register(ContentIndexActivitySource(service: SemanticFileSearchService.shared))
        if FeatureProcess.enabled {
            center.register(AgentRunActivitySource(model: FeatureActivityMirror.shared))
        } else if let model = askConversationWindowController?.model {
            center.register(AgentRunActivitySource(model: model))
        }
        return center
    }()

    // swiftlint:disable:next function_body_length
    init(conversationCacheFactory: @escaping @Sendable () throws -> any AskCaching = {
        try AskConversationCache(url: AskConversationCache.defaultURL())
    }, wordBookFactory: @escaping @Sendable () throws -> any AskWordBookStoring = {
        SQLiteAskWordBookStore(url: SQLiteAskWordBookStore.defaultURL())
    }, noteFactory: @escaping @Sendable () throws -> any AskNoteStoring = {
        SQLiteAskNoteStore(url: SQLiteAskNoteStore.defaultURL())
    }, moduleHealthDirectory: URL = ModuleHealthStore.directory()) {
        let storage = StorageModules(healthDirectory: moduleHealthDirectory,
            conversationFactory: conversationCacheFactory, wordBookFactory: wordBookFactory, noteFactory: noteFactory)
        noteStore = storage.notes
        wordBookStore = storage.words
        conversationCache = FeatureProcess.peer.map { FeatureAskCache(connection: $0) as any AskCaching } ?? storage.conversations
        mediaModules = MediaExtractionModules(healthDirectory: moduleHealthDirectory)
        nativeSystemModule = NativeSystemModule(worker: nativeSystemCommands, healthDirectory: moduleHealthDirectory)
        whisperInferenceModule = WhisperInferenceModule(pool: localInferenceWorkers, healthDirectory: moduleHealthDirectory)
        playbackModule = PlaybackModule(pool: clipboardPlaybackWorkers, healthDirectory: moduleHealthDirectory)
        fileIndexModule = FileIndexModule(index: AskFileIndex.shared, healthDirectory: moduleHealthDirectory)
        semanticReaderModules = SemanticReaderModules(readers: SemanticFileSearchService.shared.readers, healthDirectory: moduleHealthDirectory)
        semanticModelModules = SemanticModelModules(readers: SemanticFileSearchService.shared.embeddingOwners, healthDirectory: moduleHealthDirectory)
        let storageRegistrations = storage.registry.registrations.filter {
            $0.id != .conversations || FeatureProcess.owns(.host)
        }
        let registrations = storageRegistrations + mediaModules.registrations + semanticReaderModules.registrations + semanticModelModules.registrations + [nativeSystemModule.registration, whisperInferenceModule.registration, playbackModule.registration, fileIndexModule.registration]
        moduleRegistry = ModuleRegistry(registrations.filter { !FeatureProcess.enabled || FeatureProcess.role.modules.contains($0.id) })
        modelLibrary = AskModelLibrary(defaults: settingsStore.defaults, automaticallyLoadsCatalog: !FeatureIsolationProbe.enabled)
        let screenCapturePermission = FeatureIsolationProbe.enabled
            ? ScreenCapturePermission(preflight: { true }, requestAccess: { true }, openURL: { _ in })
            : ScreenCapturePermission.live
        self.screenCapturePermission = screenCapturePermission
        screenCapture = FeatureIsolationProbe.enabled ? FeatureIsolationProbe.Screen() : ScreenCaptureService(permission: screenCapturePermission)
        SettingsWindowController.shared.moduleRegistry = moduleRegistry
        SettingsWindowController.shared.modelLibrary = modelLibrary
        hotkeyService = FeatureProcess.enabled
            ? FeatureRemoteHotkeys() : EventTapHotkeyService(settingsStore: settingsStore)
        audioRecorder = FeatureProcess.owns(.voice) ? SwitchableAudioRecorder(
            settingsStore: settingsStore,
            audioDeviceManager: audioDeviceManager
        ) : FeatureAudioRecorder()
        overlayController = OverlayController(appState: appState, settingsStore: settingsStore)
        clipboard = SystemClipboardService()
        outputPostProcessor = OpenCCOutputPostProcessor(settingsStore: settingsStore)
        askAnswerWindowController = AskAnswerWindowController(
            clipboard: clipboard,
            settingsStore: settingsStore,
            outputPostProcessor: outputPostProcessor
        )
        soundEffectPlayer = SoundEffectPlayer(settingsStore: settingsStore)
        textInjector = AXTextInjector()
        Logger(subsystem: "ai.gulu.app.typeflux", category: "DIContainer")
            .debug("DIContainer initialized — Logger test message")
        historyStore = SQLiteHistoryStore()
        clipboardHistoryStore = SQLiteClipboardHistoryStore(thumbnailPreparation: { ClipboardThumbnailProvider.prepare($0) })
        SettingsWindowController.shared.clipboardHistoryStore = clipboardHistoryStore
        let settingsForClipboard = settingsStore
        clipboardMonitor = ClipboardMonitor(
            store: clipboardHistoryStore,
            isEnabled: { settingsForClipboard.clipboardHistoryEnabled },
            policy: { settingsForClipboard.clipboardCapturePolicy() },
            captureWorker: ClipboardCaptureWorker()
        )
        clipboardPanelController = ClipboardPanelController(settingsStore: settingsStore)
        let permissionSettings = settingsStore
        mcpRegistry = MCPRegistry(settingsStore: MCPSettingsStore(defaults: permissionSettings.defaults),
                                  onToolsChanged: { definitions, identities in
            await MainActor.run { permissionSettings.registerToolPermissions(definitions, identities: identities) }
        })
        analyticsReporter = FeatureProcess.enabled && FeatureProcess.role != .host
            ? FeatureProcessAnalyticsReporter()
            : SettingsAwareAnalyticsEventReporter(settingsStore: settingsStore)
        permissionStatusAnalyticsMonitor = PermissionStatusAnalyticsMonitor(
            defaults: settingsStore.defaults,
            reporter: analyticsReporter
        )
        usageDailySummaryReporter = UsageDailySummaryReporter(
            defaults: settingsStore.defaults,
            reporter: analyticsReporter
        )
        ollamaPullActivity = OllamaPullActivitySource()
        ollamaModelManager = OllamaLocalModelManager(analyticsReporter: analyticsReporter,
                                                     pullReporter: ollamaPullActivity)
        llmAgentService = LLMAgentRouter(
            settingsStore: settingsStore,
            remote: OpenAICompatibleAgentService(settingsStore: settingsStore),
            ollama: OllamaAgentService()
        )
        notificationService = SystemLocalNotificationService.shared
        cloudLoginSyncCoordinator = FeatureProcess.owns(.host) ? CloudLoginSyncCoordinator(
            settingsStore: settingsStore, languageProvider: { $0.effectiveLLMProvider }
        ) : nil
        cloudDataSyncCoordinator = FeatureProcess.owns(.host) ? CloudDataSyncCoordinator.shared : nil
        localModelManager = LocalModelManager(analyticsReporter: analyticsReporter)
        bundledModelAutoSetup = BundledModelAutoSetup(linker: localModelManager)
        autoModelDownloadService = AutoModelDownloadService(
            modelManager: localModelManager,
            settingsStore: settingsStore,
            notificationService: notificationService
        )
        llmService = LLMRouter(
            settingsStore: settingsStore,
            openAICompatible: OpenAICompatibleLLMService(settingsStore: settingsStore),
            ollama: OllamaLLMService(settingsStore: settingsStore, modelManager: ollamaModelManager)
        )
        sttRouter = STTRouter(
            settingsStore: settingsStore,
            whisper: WhisperAPITranscriber(settingsStore: settingsStore),
            freeSTT: FreeSTTTranscriber(settingsStore: settingsStore),
            appleSpeech: AppleSpeechTranscriber(),
            localModel: LocalModelTranscriber(settingsStore: settingsStore, modelManager: localModelManager),
            multimodal: MultimodalLLMTranscriber(settingsStore: settingsStore),
            aliCloud: AliCloudRealtimeTranscriber(settingsStore: settingsStore),
            doubaoRealtime: DoubaoRealtimeTranscriber(settingsStore: settingsStore),
            googleCloud: GoogleCloudSpeechTranscriber(settingsStore: settingsStore),
            groq: WhisperAPITranscriber(
                settingsStore: settingsStore,
                baseURLOverride: "https://api.groq.com/openai/v1",
                apiKeyOverride: { [settingsStore] in settingsStore.groqSTTAPIKey },
                modelOverride: { [settingsStore] in settingsStore.groqSTTModel }
            ),
            soniox: SonioxTranscriber(settingsStore: settingsStore),
            typefluxOfficial: TypefluxOfficialTranscriber(),
            typefluxCloudLoginFallbackLocalModel: DefaultSenseVoiceFallbackTranscriber(
                modelManager: localModelManager
            ),
            autoModelDownloadService: autoModelDownloadService
        )
        let settings = settingsStore
        // The workflow assistant's conversations are ordinary Ask conversations.
        AskWorkflowEditorWindowController.shared.assistantDependencies = { [weak self] in
            guard let model = self?.askConversationWindowController?.model else { return nil }
            return .init(api: model.api, session: { model.session() ?? (AskRoutedAPI.localOwner, "") },
                         deviceId: model.deviceId, modelLibrary: model.modelLibrary, inference: model.customInference,
                         prefersLocal: { settings.askNewConversationsStayLocal }, defaults: settings.defaults)
        }
        // A test run's "run another keyword" types it into the launcher.
        AskWorkflowEditorWindowController.shared.openInLauncher = { [weak self] text in
            guard let controller = self?.askConversationWindowController else { return false }
            controller.model.finishPluginResult()
            controller.model.launcherDraft.text = text
            controller.showLauncher()
            return true
        }
    }
}

private extension DIContainer {
    func makeStitchPanel(toolStyles: ScreenshotToolStyleStore,
                         uploadTargets: @escaping () -> [ScreenshotUploadTarget]) -> ScreenshotStitchPanelController {
        let history = clipboardHistoryStore
        let panel = ScreenshotStitchPanelController(toolStyles: toolStyles, textMeasurer: VisionTextHeightMeasurer(),
            sensitiveScanner: sensitiveInfoScanner, clipboardEntries: { ClipboardFeed.entries(in: history) })
        panel.uploadTargets = uploadTargets
        return panel
    }
}
