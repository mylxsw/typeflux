// swiftlint:disable file_length
import AppKit
import Foundation
import UniformTypeIdentifiers

/// Runs one screenshot at a time, from the shortcut, the launcher or the menu bar.
///
/// `idle → capturing → selecting → editing → finishing → idle`. A scrolling capture goes
/// `editing → scrolling → editingLongImage → finishing`. Every way out (esc, a failure, a
/// finished copy or save) goes through `teardown()`, which closes the overlay, stops a
/// scrolling capture and drops the frozen or joined images. Recognizing text, translating and
/// asking the AI hand the rendered image to `followUpHandler` (the launcher) instead of the clipboard.
///
/// Images opened from a file, the clipboard or the stitch panel go `idle → editingLongImage`: the
/// long image editor with the crop tool, saving as their source allows (`editSource`).
@MainActor
final class ScreenshotCoordinator {
    enum State: Equatable {
        case idle
        /// Freezing the displays.
        case capturing
        /// Framing: nothing chosen yet.
        case selecting
        /// A region is chosen and can still be adjusted and marked up.
        case editing
        /// The region is captured live while it scrolls.
        case scrolling
        /// The joined long image is being marked up.
        case editingLongImage
        /// The image is being encoded and delivered.
        case finishing
    }

    typealias Encoder = @Sendable (CGImage, CGFloat) throws -> Data
    typealias ReplacementEncoder = @Sendable (CGImage, CGFloat, UTType) -> Data?
    typealias Renderer = (ScreenSnapshot.Display, CGRect, [ScreenshotAnnotation]) throws -> CGImage

    var analytics = FeatureUsageAnalytics()
    private var analyticsRun: FeatureUsageAnalytics.Run?
    private(set) var state: State = .idle
    /// The frozen displays for the current editor, including a suspended export.
    private(set) var snapshot: ScreenSnapshot?
    /// The capture or delivery in flight, so tests can wait for it.
    private(set) var pendingTask: Task<Void, Never>?
    private let captureQueue = ScreenshotTaskQueue<ScreenSnapshot>()
    // A missing system callback still owns its slot. Allow only one independent
    // recovery capture, and only after the normal queue has timed out.
    private let recoveryQueue = ScreenshotTaskQueue<ScreenSnapshot>()
    private var primaryTimedOut = false

    // Retire only an idle worker with no usable capture path. A late callback
    // frees its queue and automatically withdraws the retirement request.
    var needsCaptureRecovery: Bool {
        state == .idle && primaryTimedOut && captureQueue.isOccupied && recoveryQueue.isOccupied
    }

    private var displayCaptureTask: Task<Void, Never>?
    private var captureTimeoutTask: Task<Void, Never>?
    var captureTimeout: Duration = .seconds(5)
    var displayTargets: () -> (preferred: CGDirectDisplayID?, expected: [CGDirectDisplayID]) = {
        let pointer = NSEvent.mouseLocation
        var preferred: CGDirectDisplayID?
        var expected: [CGDirectDisplayID] = []
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  id != kCGNullDirectDisplay, CGDisplayIsOnline(id) != 0,
                  CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { continue }
            expected.append(id)
            if preferred == nil, screen.frame.contains(pointer) { preferred = id }
        }
        return (preferred, expected)
    }
    /// A pin's copy or save in flight, so tests can wait for it.
    private(set) var pinTask: Task<Void, Never>?

    private let capture: any ScreenCapturing
    private let permission: any ScreenCapturePermissionProviding
    private let overlay: any ScreenshotOverlayPresenting
    private let permissionGuide: any ScreenshotPermissionGuidePresenting
    private let toast: any ScreenshotToastPresenting
    private let output: any ScreenshotOutputting
    private let saveDirectory: () -> URL
    private let now: () -> Date
    private let relaunch: () -> Void
    private let encode: Encoder
    private let encodeReplacement: ReplacementEncoder
    private let render: Renderer
    private let longImageEditor: any ScreenshotLongImagePresenting
    /// Joins several images; it outlives the sessions that edit its result or capture into it.
    let stitch: any ScreenshotStitchPresenting
    /// Where the image being edited came from, when it was opened rather than captured.
    private(set) var editSource: ScreenshotEditSource?
    /// The capture in progress goes into the stitch panel instead of the clipboard.
    private(set) var capturesForStitch = false
    /// Loading opened files, so tests can wait for it.
    private(set) var openTask: Task<Void, Never>?
    private var pendingFileLoads = 0
    /// Where opened images are edited: the display with the pointer, in global Quartz points.
    var editorScreen: () -> CGRect = {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let id = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        return CGDisplayBounds(id ?? CGMainDisplayID())
    }
    /// Screenshots pinned above other windows; they outlive the session that made them.
    let pins: any ScreenshotPinPresenting
    private let makeScrollCapture: @MainActor (ScrollCaptureRegion) -> any ScrollCapturing
    /// The scrolling capture in progress.
    private(set) var scrollCapture: (any ScrollCapturing)?
    /// `jtgd`: the region goes straight to a scrolling capture once it is chosen.
    private var scrollsOnCommit = false
    /// `ocr`, `jtai`: the region goes straight to this follow-up once it is chosen.
    private(set) var followUpOnCommit: ScreenshotFollowUp?
    /// Recognizes text, translates and asks the AI; set by the app.
    weak var followUpHandler: (any ScreenshotFollowUpHandling)?
    /// Bumped by every teardown, so a capture or delivery from an earlier session is ignored.
    private var session = 0
    /// The suspended editor can be restored on upload failure until another capture or editor takes over.
    private struct UploadRecovery {
        let id = UUID()
        let state: State
        let action: ScreenshotOutputAction
        var failedWhileOpening = false
    }
    private var uploadRecovery: UploadRecovery?
    var isRecordingActive: () -> Bool = { false }
    var onRecordingRequested: ((ScreenRecordingFormat, ScreenRecordingTarget?) -> Void)?
    /// Records the saved file when there is no successful pasteboard copy for history to capture.
    var onSavedWithoutCopy: ((URL) -> Void)?
    /// Uploads an encoded screenshot to the host with this id, or to the default host when nil.
    var onUpload: ((Data, UUID?, ((Bool) -> Void)?) -> Void)?
    /// The editor asked for the image host settings.
    var onOpenImageHostSettings: (() -> Void)?

    func prewarm() {
        guard state == .idle else { return }
        overlay.prewarm()
    }

    init(capture: any ScreenCapturing,
         permission: any ScreenCapturePermissionProviding,
         overlay: any ScreenshotOverlayPresenting,
         permissionGuide: any ScreenshotPermissionGuidePresenting,
         toast: any ScreenshotToastPresenting,
         output: any ScreenshotOutputting,
         saveDirectory: @escaping () -> URL,
         now: @escaping () -> Date = Date.init,
         relaunch: @escaping () -> Void = {},
         encode: @escaping Encoder = { try ScreenshotImageExporter.png($0, scale: $1) },
         encodeReplacement: @escaping ReplacementEncoder = { ScreenshotImageLoader.encode($0, scale: $1, as: $2) },
         render: @escaping Renderer = { try ScreenshotRenderer.render($0, crop: $1, annotations: $2) },
         longImageEditor: (any ScreenshotLongImagePresenting)? = nil,
         pins: (any ScreenshotPinPresenting)? = nil,
         stitch: (any ScreenshotStitchPresenting)? = nil,
         makeScrollCapture: @escaping @MainActor (ScrollCaptureRegion) -> any ScrollCapturing = ScreenshotCoordinator
             .scrollCapture(for:)) {
        self.capture = capture
        self.permission = permission
        self.overlay = overlay
        self.permissionGuide = permissionGuide
        self.toast = toast
        self.output = output
        self.saveDirectory = saveDirectory
        self.now = now
        self.relaunch = relaunch
        self.encode = encode
        self.encodeReplacement = encodeReplacement
        self.render = render
        self.longImageEditor = longImageEditor ?? ScreenshotLongImageEditorController()
        self.pins = pins ?? ScreenshotPinController()
        self.stitch = stitch ?? ScreenshotStitchPanelController()
        self.makeScrollCapture = makeScrollCapture
    }

    /// A scrolling capture with the real stream, wheel events and panels.
    static func scrollCapture(for region: ScrollCaptureRegion) -> any ScrollCapturing {
        ScrollCaptureSession(region: region, source: ScreenCaptureStreamFrameSource(), driver: ScrollDriver(),
                             monitor: ScrollUserActivityMonitor(), presenter: ScrollCaptureOverlayController())
    }

    /// Starts one screenshot session at a time. With a `followUp`, the chosen region
    /// goes straight to it instead of the editor.
    func start(mode: ScreenshotMode = .region, followUp: ScreenshotFollowUp? = nil) {
        guard FeatureProcess.owns(.screenshot) else {
            FeatureProcess.send(FeatureScreenshotRequest(mode: mode, followUp: followUp).command); return
        }
        guard !isRecordingActive() else { ShortcutLatency.record(.blocked); toast.show(.recordingBusy); return }
        if mode == .recording || mode == .gif {
            guard state == .idle else { toast.show(.busy); return }
            discardUploadRecovery()
            onRecordingRequested?(mode == .gif ? .gif : .mp4, nil)
            return
        }
        guard state == .idle else {
            ShortcutLatency.record(.blocked)
            return
        }
        discardUploadRecovery()
        analyticsRun = analytics.start(.screenshot, properties: ["capture_mode": mode.rawValue, "entry_point": "screenshot"])
        guard permission.isGranted else {
            analyticsRun?.finish(.failed, properties: ["error_kind": "permission_denied"])
            analyticsRun = nil
            ShortcutLatency.record(.blocked)
            presentPermissionGuide(mode: mode, followUp: followUp)
            return
        }
        permissionGuide.dismiss()
        state = .capturing
        followUpOnCommit = followUp
        if !captureQueue.isOccupied { primaryTimedOut = false }
        beginDisplayCapture(mode: mode, followUp: followUp, recovering: primaryTimedOut)
    }

    private func beginDisplayCapture(mode: ScreenshotMode, followUp: ScreenshotFollowUp?, recovering: Bool) {
        let session = session
        let (preferredDisplay, expectedDisplays) = displayTargets()
        captureTimeoutTask = Task { [weak self, captureTimeout] in
            do { try await Task.sleep(for: captureTimeout) } catch { return }
            guard !Task.isCancelled, let self, self.session == session else { return }
            if !recovering {
                primaryTimedOut = true
                if state == .capturing, followUp == .recognizeText, !recoveryQueue.isOccupied {
                    // Fence both late frames and the cancelled caller's completion.
                    self.session += 1
                    stopCapturingDisplays()
                    beginDisplayCapture(mode: mode, followUp: followUp, recovering: true)
                    return
                }
            }
            captureTimedOut(session: session)
        }
        let capture: any ScreenCapturing = recovering ? self.capture.recoveryCapturer : self.capture
        let captureQueue = recovering ? recoveryQueue : self.captureQueue
        let displayCaptureTask = Task { [weak self] in
            ShortcutLatency.record(.captureStarted)
            let result: Result<ScreenSnapshot, Error>
            do {
                result = try await .success(captureQueue.capture {
                    try await capture.progressiveSnapshot(preferredDisplayID: preferredDisplay,
                                                          expectedDisplayIDs: expectedDisplays) { [weak self] part in
                        guard let self, self.session == session, self.captureTimeoutTask != nil else { return }
                        self.presentCapture(part, mode: mode, preferredDisplay: preferredDisplay)
                    }
                })
            } catch {
                result = .failure(error)
            }
            ShortcutLatency.record(.captureFinished)
            self?.completeDisplayCapture(result, mode: mode, followUp: followUp,
                                         preferredDisplay: preferredDisplay, session: session)
        }
        self.displayCaptureTask = displayCaptureTask
        pendingTask = displayCaptureTask
    }

    /// Esc, or anything else that abandons the screenshot.
    func cancel() {
        teardown()
    }

    func handle(_ event: ScreenshotOverlayEvent) {
        switch event {
        case .committed:
            if state == .selecting { state = .editing }
            if state == .editing, scrollsOnCommit {
                scrollsOnCommit = false
                overlay.startScrollCapture()
            } else if state == .editing, let followUp = followUpOnCommit {
                followUpOnCommit = nil
                overlay.finish(.followUp(followUp))
            }
        case let .scroll(displayID, rect):
            startScrollCapture(displayID: displayID, rect: rect)
        case .cancelled:
            // ✕ in the editor of a stitched image ends the whole stitch, like the panel's Cancel.
            if case .stitch = editSource { stitch.close() }
            teardown()
        case .back:
            guard case .stitch = editSource else { return }
            teardown()
            stitch.show()
        case .openImageHostSettings:
            teardown()
            onOpenImageHostSettings?()
        case let .colorPicked(hex):
            guard state == .selecting || state == .editing else { return }
            output.copy(text: hex)
            toast.show(.colorCopied(hex))
        case let .finish(action, displayID, rect, annotations, beautification):
            finish(action, displayID: displayID, rect: rect, annotations: annotations, beautification: beautification)
        }
    }

    // MARK: Permission

    /// Asks the system once (its prompt also lists Typeflux in System Settings) and
    /// shows the guide every time access is missing.
    private func presentPermissionGuide(mode: ScreenshotMode, followUp: ScreenshotFollowUp? = nil) {
        permission.requestOnce()
        permissionGuide.show(actions: ScreenshotPermissionGuideActions(
            openSettings: { [weak self] in self?.permission.openSystemSettings() },
            recheck: { [weak self] in self?.recheckPermission(mode: mode, followUp: followUp) ?? false },
            restart: { [weak self] in self?.relaunch() },
            later: { [weak self] in self?.permissionGuide.dismiss() }
        ))
    }

    /// "Check again" in the guide: starts the screenshot once access is there.
    func recheckPermission(mode: ScreenshotMode = .region, followUp: ScreenshotFollowUp? = nil) -> Bool {
        guard permission.isGranted else { return false }
        permissionGuide.dismiss()
        start(mode: mode, followUp: followUp)
        return true
    }

    // MARK: Session

    private func captureTimedOut(session: Int) {
        guard self.session == session else { return }
        if state == .selecting || state == .editing {
            stopCapturingDisplays()
            toast.show(.displayUnavailable)
        } else if state == .capturing {
            ShortcutLatency.record(.failed)
            analyticsRun?.finish(.failed, properties: ["error_kind": "capture_timeout"])
            teardown()
            toast.show(.captureTimedOut)
        }
    }

    private func completeDisplayCapture(_ result: Result<ScreenSnapshot, Error>, mode: ScreenshotMode,
                                        followUp: ScreenshotFollowUp?, preferredDisplay: CGDirectDisplayID?,
                                        session: Int) {
        guard self.session == session, captureTimeoutTask != nil else { return }
        captureTimeoutTask?.cancel()
        captureTimeoutTask = nil
        displayCaptureTask = nil
        switch result {
        case let .success(snapshot):
            if state == .capturing {
                guard !snapshot.displays.isEmpty else {
                    captureFailed(ScreenCaptureError.unavailable, mode: mode, followUp: followUp)
                    return
                }
                presentCapture(snapshot, mode: mode, preferredDisplay: preferredDisplay)
            }
            guard self.session == session, state == .selecting || state == .editing else { return }
            let targetMissing = mode == .fullScreen && snapshot.displays.allSatisfy { $0.id != preferredDisplay }
            if targetMissing || !snapshot.failedDisplayIDs.isEmpty {
                toast.show(.displayUnavailable)
            }
        case let .failure(error):
            if state == .capturing {
                captureFailed(error, mode: mode, followUp: followUp)
            } else if state == .selecting || state == .editing {
                toast.show(.displayUnavailable)
            }
        }
    }

    private func presentCapture(_ part: ScreenSnapshot, mode: ScreenshotMode, preferredDisplay: CGDirectDisplayID?) {
        guard !part.displays.isEmpty else { return }
        switch state {
        case .capturing:
            snapshot = part
            state = .selecting
            scrollsOnCommit = mode == .scrolling
            overlay.present(part) { [weak self] event in self?.handle(event) }
        case .selecting, .editing:
            snapshot?.displays.append(contentsOf: part.displays)
            overlay.append(part)
        default:
            return
        }
        if state == .selecting, mode == .fullScreen, let preferredDisplay, part.display(id: preferredDisplay) != nil {
            overlay.selectFullScreen(displayID: preferredDisplay)
        }
    }

    private func captureFailed(_ error: Error, mode: ScreenshotMode, followUp: ScreenshotFollowUp?) {
        ShortcutLatency.record(.failed)
        analyticsRun?.finish(.failed, properties: ["error_kind": "capture_failed"])
        teardown()
        if (error as? ScreenCaptureError) == .permissionDenied {
            presentPermissionGuide(mode: mode, followUp: followUp)
        } else {
            toast.show(.failed)
        }
    }

    private func finish(_ action: ScreenshotOutputAction, displayID: CGDirectDisplayID, rect: CGRect,
                        annotations: [ScreenshotAnnotation], beautification: ScreenshotBeautification = .init()) {
        guard state == .selecting || state == .editing || state == .editingLongImage,
              let display = snapshot?.display(id: displayID) else { return }
        let replacingOriginal: (URL, UTType)?
        if action == .replaceOriginal {
            guard state == .editingLongImage, case let .file(url, type?) = editSource else { return }
            replacingOriginal = (url, type)
        } else {
            replacingOriginal = nil
        }
        if action == .record {
            guard state != .editingLongImage, annotations.isEmpty else { return }
            let region = ScreenRecordingTarget.region(displayID: displayID, rect: rect.intersection(display.frame))
            analyticsRun?.finish(.completed, properties: ["action": "record"])
            teardown()
            onRecordingRequested?(.mp4, region)
            return
        }
        let notes: [ScreenshotCounterNote]
        if case .followUp = action {
            notes = []
        } else {
            notes = ScreenshotCounterNote.entries(in: annotations, crop: rect)
        }
        let hasNoteHistory = state == .editingLongImage
            ? longImageEditor.hasCounterNoteHistory : overlay.hasCounterNoteHistory(displayID: displayID)
        let recoveryState = !notes.isEmpty || hasNoteHistory ? state : nil
        let image: CGImage
        do {
            // Only the rendered image leaves the overlay, so nothing under a mosaic is ever copied or saved.
            let base: CGImage
            if let foreground = overlay.backgroundRemovedImage(displayID: displayID, rect: rect) {
                let processed = ScreenSnapshot.Display(id: display.id, frame: rect, scale: display.scale, image: foreground)
                base = try render(processed, rect, annotations)
            } else {
                base = try render(display, rect, annotations)
            }
            let annotated = try ScreenshotCounterNoteLayout.append(to: base, source: display, crop: rect, notes: notes)
            image = try ScreenshotBeautificationRenderer.render(annotated, scale: display.scale, settings: beautification)
        } catch {
            if recoveryState == nil, replacingOriginal == nil {
                analyticsRun?.finish(.failed, properties: ["error_kind": "render_failed"])
                teardown()
            }
            toast.show(.failed)
            return
        }
        if action == .addToStitch || (capturesForStitch && Self.addsToStitch(action)) {
            analyticsRun?.finish(.completed, properties: ["action": "addToStitch"])
            analytics.event(.screenshot, "action_executed", properties: ["action": "addToStitch"])
            teardown()
            addToStitch([ScreenshotLoadedImage(image: image, scale: display.scale, url: nil, type: nil)])
            return
        }
        // Copying, saving or handing on a stitched image ends the stitch.
        if case .stitch = editSource { stitch.close() }
        if action == .pin {
            // A long image has no place on screen to pin to; the long image editor offers no pin.
            guard state != .editingLongImage else { return }
            let imageSize = CGSize(width: CGFloat(image.width) / display.scale,
                                   height: CGFloat(image.height) / display.scale)
            let pinRect: CGRect
            if beautification.isEnabled {
                pinRect = CGRect(x: rect.midX - imageSize.width / 2, y: rect.midY - imageSize.height / 2,
                                 width: imageSize.width, height: imageSize.height)
            } else {
                pinRect = notes.isEmpty ? rect : CGRect(origin: rect.origin, size: imageSize)
            }
            analyticsRun?.finish(.completed, properties: ["action": "pin"])
            analytics.event(.screenshot, "action_executed", properties: ["action": "pin"])
            teardown()
            pins.pin(image, scale: display.scale, at: pinRect) { [weak self] event in self?.handlePin(event) }
            return
        }
        if case let .followUp(followUp) = action {
            let isLongImage = state == .editingLongImage
            guard let followUpHandler else {
                analyticsRun?.finish(.failed, properties: ["error_kind": "follow_up_unavailable"])
                teardown()
                toast.show(.failed)
                return
            }
            analyticsRun?.finish(.completed, properties: ["action": followUp.rawValue])
            analytics.event(.screenshot, "action_executed", properties: ["action": followUp.rawValue])
            teardown()
            followUpHandler.handle(followUp, image: ScreenshotFollowUpImage(image: image, scale: display.scale,
                                                                           isLongImage: isLongImage))
            return
        }
        if let (url, type) = replacingOriginal {
            beginReplacing(url, type: type, image: image, scale: display.scale)
            return
        }
        // Keep the counter document alive until its output succeeds so a failure can return to editing.
        let source = editSource
        state = .finishing
        stopCapturingDisplays()
        if let recoveryState {
            setExportInProgress(true, editor: recoveryState)
        } else {
            overlay.dismiss()
            longImageEditor.dismiss()
            snapshot = nil
        }
        let scale = display.scale, session = session, encode = encode
        pendingTask = Task { [weak self] in
            let png = await Task.detached(priority: .userInitiated) { try? encode(image, scale) }.value
            self?.deliver(png, action: action, source: source, session: session, recoveryState: recoveryState)
        }
    }

    /// What a capture taken for the stitch panel does instead of its usual output.
    private static func addsToStitch(_ action: ScreenshotOutputAction) -> Bool {
        switch action {
        case .copy, .save, .copyAndSave, .addToStitch: true
        default: false
        }
    }

    private func deliver(_ png: Data?, action: ScreenshotOutputAction, source: ScreenshotEditSource?,
                         session: Int, recoveryState: State?) {
        guard session == self.session, state == .finishing else { return }
        defer {
            if recoveryState == nil { teardown() }
        }
        guard let png else {
            if let recoveryState {
                resolveExport(success: false, action: action, recoveryState: recoveryState)
            } else {
                analyticsRun?.finish(.failed, properties: ["error_kind": "encoding_failed"])
            }
            toast.show(.failed)
            return
        }
        if let recoveryState, case let .upload(hostID) = action, let onUpload {
            analytics.event(.screenshot, "action_executed", properties: ["action": action.analyticsName])
            let recovery = UploadRecovery(state: recoveryState, action: action)
            uploadRecovery = recovery
            if recoveryState == .editingLongImage {
                longImageEditor.setExportInProgress(true, hideWindow: true)
            }
            pendingTask = nil
            state = .idle
            onUpload(png, hostID) { [weak self] success in
                self?.completeUpload(success: success, recoveryID: recovery.id)
            }
            return
        }
        let succeeded = send(png, action: action, source: source, run: recoveryState == nil ? analyticsRun : nil)
        if let recoveryState, session == self.session, state == .finishing {
            resolveExport(success: succeeded, action: action, recoveryState: recoveryState)
        }
    }

    private func completeUpload(success: Bool, recoveryID: UUID) {
        guard let recovery = uploadRecovery, recovery.id == recoveryID, state == .idle else { return }
        // Let an in-flight open claim its editor first. If loading fails, the screenshot can still return.
        if !success, pendingFileLoads > 0 {
            uploadRecovery?.failedWhileOpening = true
            return
        }
        uploadRecovery = nil
        resolveExport(success: success, action: recovery.action, recoveryState: recovery.state)
    }

    private func resolveExport(success: Bool, action: ScreenshotOutputAction, recoveryState: State) {
        if success {
            analyticsRun?.finish(.completed, properties: ["action": action.analyticsName])
            teardown()
        } else {
            state = recoveryState
            pendingTask = nil
            setExportInProgress(false, editor: recoveryState)
        }
    }

    private func setExportInProgress(_ inProgress: Bool, editor: State) {
        if editor == .editingLongImage {
            longImageEditor.setExportInProgress(inProgress, hideWindow: false)
        } else {
            overlay.setExportInProgress(inProgress)
        }
    }

    private func beginReplacing(_ url: URL, type: UTType, image: CGImage, scale: CGFloat) {
        state = .finishing
        setExportInProgress(true, editor: .editingLongImage)
        let session = session
        let encodeReplacement = encodeReplacement
        pendingTask = Task { [weak self] in
            let data = await Task.detached(priority: .userInitiated) { encodeReplacement(image, scale, type) }.value
            self?.replace(url, with: data, image: image, scale: scale, session: session)
        }
    }

    private func replace(_ url: URL, with data: Data?, image: CGImage, scale: CGFloat, session: Int) {
        guard session == self.session, state == .finishing else { return }
        analytics.event(.screenshot, "action_executed", properties: ["action": "replaceOriginal"])
        guard let data else {
            resolveExport(success: false, action: .replaceOriginal, recoveryState: .editingLongImage)
            toast.show(.failed)
            return
        }
        do {
            try output.replace(url, with: data)
            analyticsRun?.finish(.completed, properties: ["action": "replaceOriginal", "result_type": "saved"])
            teardown()
            toast.show(.replaced(url))
        } catch {
            // The edits are not lost: they go to the clipboard, with the reason.
            let recovered = (try? encode(image, scale)).map { output.copy($0) } ?? false
            resolveExport(success: false, action: .replaceOriginal, recoveryState: .editingLongImage)
            toast.show(recovered ? .savedAsCopy(reason: error.localizedDescription) : .failed)
        }
    }

    /// Copies or saves an encoded screenshot and says how it went.
    @discardableResult
    private func send(_ png: Data, action: ScreenshotOutputAction, source: ScreenshotEditSource? = nil,
                      run: FeatureUsageAnalytics.Run? = nil) -> Bool {
        analytics.event(.screenshot, "action_executed", properties: ["action": action.analyticsName])
        switch action {
        case .copy:
            let copied = output.copy(png)
            run?.finish(copied ? .completed : .failed, properties: ["action": "copy", "result_type": copied ? "copied" : "copy_failed"])
            toast.show(copied ? .copied : .failed)
            return copied
        case .followUp, .pin, .record, .replaceOriginal, .addToStitch:
            // Handed over in `finish` without encoding; never delivered here.
            return false
        case let .upload(hostID):
            // The upload card at the bottom of the screen reports progress and the link from here on.
            guard let onUpload else {
                run?.finish(.failed, properties: ["action": "upload", "error_kind": "upload_unavailable"])
                toast.show(.failed)
                return false
            }
            onUpload(png, hostID, nil)
            run?.finish(.completed, properties: ["action": "upload", "result_type": "upload_started"])
            return true
        case .save, .copyAndSave:
            let copied = action == .copyAndSave && output.copy(png)
            do {
                let url: URL
                // An opened file keeps its original: Save writes a copy beside it.
                if case let .file(original, _) = source {
                    url = try output.saveCopy(png, nextTo: original)
                } else {
                    url = try output.save(png, in: saveDirectory(), date: now())
                }
                if !copied { onSavedWithoutCopy?(url) }
                run?.finish(.completed, properties: ["action": action.analyticsName, "result_type": "saved"])
                toast.show(.saved(url))
                return true
            } catch {
                // Never lose the shot: it goes to the clipboard instead, with the reason.
                let recovered = copied || output.copy(png)
                run?.finish(.failed, properties: ["action": action.analyticsName, "error_kind": "save_failed",
                                                 "result_type": recovered ? "clipboard_fallback" : "failed"])
                toast.show(recovered ? .savedAsCopy(reason: error.localizedDescription) : .failed)
                return false
            }
        }
    }

    // MARK: Opened images

    /// Opens image files: one is edited, several go to the stitch panel. Files load off the main thread;
    /// what cannot be read is skipped with a notice.
    func open(_ request: FeatureScreenshotOpenRequest) {
        guard FeatureProcess.owns(.screenshot) else { FeatureProcess.send(request.command); return }
        let urls = request.urls
        guard !urls.isEmpty else {
            if request.intent == .stitch { addToStitch([]) }
            return
        }
        pendingFileLoads += 1
        openTask = Task { [weak self] in
            let results = await Task.detached(priority: .userInitiated) {
                urls.map { url in Result { try ScreenshotImageLoader.load(url) } }
            }.value
            self?.didLoad(results, request: request)
        }
    }

    private func didLoad(_ results: [Result<ScreenshotLoadedImage, Error>], request: FeatureScreenshotOpenRequest) {
        defer {
            pendingFileLoads -= 1
            if pendingFileLoads == 0, let recovery = uploadRecovery, recovery.failedWhileOpening {
                completeUpload(success: false, recoveryID: recovery.id)
            }
        }
        let images = results.compactMap { try? $0.get() }
        if images.count < results.count {
            let tooLarge = results.contains {
                if case let .failure(error) = $0, case .tooLarge = error as? ScreenshotImageLoadError { return true }
                return false
            }
            toast.show(tooLarge ? .imageTooLarge : .imageUnreadable)
        }
        let stitches = request.intent == .stitch || (request.intent == .automatic && results.count > 1)
        if stitches {
            guard !images.isEmpty || request.intent == .stitch else { return }
            addToStitch(images)
        } else if let image = images.first {
            let source: ScreenshotEditSource = request.fromClipboard ? .clipboard
                : .file(image.url ?? request.urls[0], image.type)
            edit(image.image, scale: image.scale, source: source)
        }
    }

    /// Opens an image in the long image editor, saving as its source allows.
    func edit(_ image: CGImage, scale: CGFloat, source: ScreenshotEditSource) {
        guard state == .idle, !isRecordingActive() else {
            toast.show(.busy)
            return
        }
        discardUploadRecovery()
        analyticsRun = analytics.start(.screenshot, properties: ["capture_mode": "edit",
                                                                 "entry_point": source.analyticsName])
        let display = Self.editorDisplay(image, scale: scale)
        snapshot = ScreenSnapshot(displays: [display], windows: [])
        state = .editingLongImage
        editSource = source
        longImageEditor.present(display, on: editorScreen(), options: source.options()) { [weak self] event in
            self?.handle(event)
        }
    }

    /// An image as the long image editor's only display, `scale` pixels per point (at least 1).
    private static func editorDisplay(_ image: CGImage, scale: CGFloat) -> ScreenSnapshot.Display {
        let scale = max(scale, 1)
        return ScreenSnapshot.Display(id: 0, frame: CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale,
                                                           height: CGFloat(image.height) / scale),
                                      scale: scale, image: image)
    }

    /// Adds images to the stitch panel, opening it when it is closed.
    func addToStitch(_ images: [ScreenshotLoadedImage]) {
        discardUploadRecovery()
        let added = stitch.open(adding: images, on: editorScreen()) { [weak self] event in self?.handleStitch(event) }
        if added < images.count { toast.show(.stitchFull) }
    }

    /// The stitch panel's buttons.
    func handleStitch(_ event: ScreenshotStitchEvent) {
        switch event {
        case let .deliver(image, scale, action, completion):
            analytics.event(.screenshot, "stitch_delivered", properties: ["action": action.analyticsName])
            if case let .followUp(followUp) = action {
                guard let followUpHandler else {
                    toast.show(.failed)
                    completion?(false)
                    return
                }
                completion?(true)
                followUpHandler.handle(followUp, image: ScreenshotFollowUpImage(image: image, scale: scale,
                                                                               isLongImage: true))
            } else if action == .pin {
                let rect = ScreenshotPinState.fittedFrame(imageSize: CGSize(width: CGFloat(image.width) / scale,
                                                                            height: CGFloat(image.height) / scale),
                                                          in: editorScreen())
                completion?(true)
                pins.pin(image, scale: scale, at: rect) { [weak self] event in self?.handlePin(event) }
            } else {
                encodeThenOutput(image, scale: scale, action: action, completion: completion)
            }
        case .openImageHostSettings:
            onOpenImageHostSettings?()
        case .capture:
            guard state == .idle else {
                toast.show(.busy)
                stitch.show()
                return
            }
            start(mode: .region)
            // A capture that could not start (no permission, recording) leaves the panel to come back.
            if state == .idle { stitch.show() } else { capturesForStitch = true }
        case let .notice(notice):
            toast.show(notice)
        }
    }

    // MARK: Pins

    /// A pin's copy, save and "mark up again". Pins live on after their session, so copying and saving
    /// do not depend on it; marking up waits until no other screenshot is in progress.
    func handlePin(_ event: ScreenshotPinEvent) {
        switch event {
        case let .copy(image, scale):
            encodeThenOutput(image, scale: scale, action: .copy)
        case let .save(image, scale):
            encodeThenOutput(image, scale: scale, action: .save)
        case let .upload(image, scale):
            encodeThenOutput(image, scale: scale, action: .upload(hostID: nil))
        case let .edit(image, scale, screen):
            guard state == .idle, !isRecordingActive() else {
                toast.show(.busy)
                return
            }
            discardUploadRecovery()
            let display = Self.editorDisplay(image, scale: scale)
            snapshot = ScreenSnapshot(displays: [display], windows: [])
            state = .editingLongImage
            longImageEditor.present(display, on: screen) { [weak self] event in self?.handle(event) }
        }
    }

    private func encodeThenOutput(_ image: CGImage, scale: CGFloat, action: ScreenshotOutputAction,
                                  completion: ((Bool) -> Void)? = nil) {
        let encode = encode
        pinTask = Task { [weak self] in
            let png = await Task.detached(priority: .userInitiated) { try? encode(image, scale) }.value
            guard let self else { completion?(false); return }
            guard let png else {
                self.toast.show(.failed)
                completion?(false)
                return
            }
            if let completion, case let .upload(hostID) = action, let onUpload = self.onUpload {
                self.analytics.event(.screenshot, "action_executed", properties: ["action": action.analyticsName])
                onUpload(png, hostID, completion)
            } else {
                let success = self.send(png, action: action)
                completion?(success)
            }
        }
    }

    // MARK: Scrolling capture

    private func startScrollCapture(displayID: CGDirectDisplayID, rect: CGRect) {
        guard state == .selecting || state == .editing, let display = snapshot?.display(id: displayID) else { return }
        let region = ScrollCaptureRegion(displayID: displayID, displayFrame: display.frame, scale: display.scale,
                                         rect: rect.intersection(display.frame))
        guard !region.rect.isEmpty else { return }
        // The frozen picture goes away: the region is captured live from here.
        overlay.dismiss()
        snapshot = nil
        state = .scrolling
        stopCapturingDisplays()
        let capture = makeScrollCapture(region)
        scrollCapture = capture
        let session = session
        capture.start { [weak self] result in self?.didScroll(result, region: region, session: session) }
    }

    private func didScroll(_ result: ScrollCaptureResult, region: ScrollCaptureRegion, session: Int) {
        guard session == self.session, state == .scrolling else { return }
        scrollCapture = nil
        switch result {
        case let .finished(image, ending):
            let scale = max(region.scale, 1)
            let display = ScreenSnapshot.Display(
                id: region.displayID,
                frame: CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale),
                scale: scale, image: image
            )
            snapshot = ScreenSnapshot(displays: [display], windows: [])
            state = .editingLongImage
            // `jtai` with a scrolling capture: the long image goes to the AI as it is.
            if let followUp = followUpOnCommit {
                followUpOnCommit = nil
                finish(.followUp(followUp), displayID: display.id, rect: display.frame, annotations: [])
                return
            }
            longImageEditor.present(display, on: region.displayFrame) { [weak self] event in self?.handle(event) }
            if let notice = Self.toast(for: ending) { toast.show(notice) }
        case .cancelled:
            teardown()
        case .timedOut:
            analyticsRun?.finish(.failed, properties: ["error_kind": "scroll_capture_timeout"])
            teardown()
            toast.show(.captureTimedOut)
        case .failed:
            analyticsRun?.finish(.failed, properties: ["error_kind": "scroll_capture_failed"])
            teardown()
            toast.show(.failed)
        }
    }

    static func toast(for ending: ScrollCaptureEnding) -> ScreenshotToast? {
        switch ending {
        case .user, .reachedEnd: nil
        case .reachedLimit: .scrollLimitReached
        case .cannotScroll: .scrollUnavailable
        case .interrupted: .scrollInterrupted
        }
    }

    private func stopCapturingDisplays() {
        captureTimeoutTask?.cancel()
        captureTimeoutTask = nil
        displayCaptureTask?.cancel()
        displayCaptureTask = nil
    }

    private func discardUploadRecovery() {
        guard uploadRecovery != nil else { return }
        analyticsRun?.finish(.completed, properties: ["action": "upload", "result_type": "upload_started"])
        teardown()
    }

    private func teardown() {
        uploadRecovery = nil
        // A capture for the stitch panel, kept or abandoned, returns to it.
        if capturesForStitch {
            capturesForStitch = false
            stitch.show()
        }
        editSource = nil
        analyticsRun?.finish(.cancelled)
        analyticsRun = nil
        stopCapturingDisplays()
        pendingTask?.cancel()
        pendingTask = nil
        overlay.dismiss()
        longImageEditor.dismiss()
        snapshot = nil
        state = .idle
        scrollsOnCommit = false
        followUpOnCommit = nil
        session += 1
        let capture = scrollCapture
        scrollCapture = nil
        capture?.cancel()
    }
}
