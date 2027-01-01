import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// What the stitch panel hands back to `ScreenshotCoordinator`.
enum ScreenshotStitchEvent {
    /// Delivers the rendered image. Upload acknowledges completion so its editor can survive a failure.
    case deliver(CGImage, scale: CGFloat, ScreenshotOutputAction, completion: ((Bool) -> Void)? = nil)
    case openImageHostSettings
    /// "Capture one": the panel is hidden until the capture ends.
    case capture
    /// Something the user should know, such as an image that could not be read.
    case notice(ScreenshotToast)
}

/// The stitch panel as `ScreenshotCoordinator` sees it.
@MainActor
protocol ScreenshotStitchPresenting: AnyObject {
    /// The panel exists, shown or hidden while its result is edited or a capture is taken for it.
    var isOpen: Bool { get }
    /// Adds images, opening the panel on `screen` (global Quartz points) when it is closed, and shows it. With
    /// nothing to join yet it opens on picking images.
    /// - Returns: how many images fit.
    @discardableResult
    func open(adding images: [ScreenshotLoadedImage], on screen: CGRect,
              onEvent: @escaping (ScreenshotStitchEvent) -> Void) -> Int
    /// Shows the panel again after it was hidden; nothing happens when it is closed.
    func show()
    /// Ends the stitch: the images are let go.
    func close()
}

@MainActor
final class ScreenshotStitchPanelController: NSObject, ScreenshotStitchPresenting, NSWindowDelegate {
    private(set) var panel: ScreenshotStitchPanel?
    private(set) var model: ScreenshotStitchModel?
    let picker: ScreenshotStitchPicker
    /// Hides the window's buttons under the quick look, which has its own ✕ there.
    private var quickLook: AnyCancellable?
    private var onEvent: ((ScreenshotStitchEvent) -> Void)?
    /// The latest file load or export, so a second click cannot start another export meanwhile.
    private(set) var work: Task<Void, Never>?
    private var isExporting = false
    private var activeUpload: UUID?
    private let primaryDisplayHeight: () -> CGFloat
    private let settingsStore: ScreenshotStitchSettingsStore
    private let toolStyles: ScreenshotToolStyleStore
    private let textMeasurer: (any ScreenshotTextHeightMeasuring)?
    private let sensitiveScanner: (any ScreenshotSensitiveInfoScanning)?
    var uploadTargets: () -> [ScreenshotUploadTarget] = { [] }
    /// Picks files to add; the open panel by default.
    var chooseFiles: (@escaping ([URL]) -> Void) -> Void = ScreenshotStitchPanelController.runOpenPanel

    init(primaryDisplayHeight: @escaping () -> CGFloat = { NSScreen.screens.first?.frame.height ?? 0 },
         settingsStore: ScreenshotStitchSettingsStore = ScreenshotStitchSettingsStore(),
         toolStyles: ScreenshotToolStyleStore = ScreenshotToolStyleStore(),
         textMeasurer: (any ScreenshotTextHeightMeasuring)? = nil,
         sensitiveScanner: (any ScreenshotSensitiveInfoScanning)? = nil,
         clipboardEntries: @escaping @Sendable () -> [ClipboardEntry] = { [] }) {
        self.primaryDisplayHeight = primaryDisplayHeight
        self.settingsStore = settingsStore
        self.toolStyles = toolStyles
        self.textMeasurer = textMeasurer
        self.sensitiveScanner = sensitiveScanner
        picker = ScreenshotStitchPicker(clipboardEntries: clipboardEntries)
    }

    var isOpen: Bool { model != nil }
    var isVisible: Bool { panel?.isVisible ?? false }

    @discardableResult
    func open(adding images: [ScreenshotLoadedImage], on screen: CGRect,
              onEvent: @escaping (ScreenshotStitchEvent) -> Void) -> Int {
        self.onEvent = onEvent
        activeUpload = nil
        let model = model ?? ScreenshotStitchModel(
            store: settingsStore, toolStyles: toolStyles, textMeasurer: textMeasurer, sensitiveScanner: sensitiveScanner
        )
        self.model = model
        if panel == nil { panel = makePanel(model: model, on: screen) }
        if images.isEmpty, model.isEmpty, model.pendingCount == 0, !picker.isActive { picker.begin(items: []) }
        let added = picker.isActive ? picker.add(images) : model.add(images)
        show()
        return added
    }

    func show() {
        guard let panel else { return }
        DockVisibilityController.shared.windowDidShow(panel)
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        picker.reload()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
        guard let panel else { return }
        panel.orderOut(nil)
        DockVisibilityController.shared.windowDidHide(panel)
    }

    func close() {
        work?.cancel()
        work = nil
        model?.markup.close()
        model?.cancelWork()
        isExporting = false
        activeUpload = nil
        picker.end()
        quickLook = nil
        panel?.delegate = nil
        hide()
        panel?.contentView = nil
        panel = nil
        model = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestClose()
        return false
    }

    /// Images copied while the panel was in the background are listed when it is used again.
    func windowDidBecomeKey(_: Notification) {
        picker.reload()
    }

    // MARK: Actions

    // swiftlint:disable:next cyclomatic_complexity
    func perform(_ action: ScreenshotStitchView.Action) {
        guard let model else { return }
        switch action {
        case .copy: deliver(.copy)
        case .save: deliver(.save)
        case .capture:
            guard picker.isActive ? !picker.isFull : model.remainingCapacity > 0 else { return }
            activeUpload = nil
            hide()
            onEvent?(.capture)
        case .addFiles:
            chooseFiles { [weak self] urls in self?.add(urls) }
        case .pick:
            activeUpload = nil
            model.markup.setAnnotating(false)
            model.selection = nil
            model.commitCanvasDraft()
            picker.begin(items: model.items)
        case let .togglePick(id):
            if !picker.toggle(id) { onEvent?(.notice(.stitchFull)) }
        case .stitch:
            stitchPicked()
        case let .drop(urls):
            add(urls)
        case .cancel:
            cancel()
        }
    }

    /// Leaves the quick look, then picking images for a strip that stays as it was, then the stitch.
    private func cancel() {
        if picker.isQuickLooking {
            picker.isQuickLooking = false
        } else if picker.isActive, picker.hasStrip {
            picker.end()
        } else {
            requestClose()
        }
    }

    private func requestClose() {
        guard let model else { return }
        model.markup.surface?.finishCounterNote()
        model.markup.surface?.finishText()
        if model.marks.isEmpty {
            close()
        } else {
            model.markup.askToClose()
        }
    }

    private func deliver(_ action: ScreenshotOutputAction) {
        guard let model, !model.markup.editor.isDragging else { return }
        if case .upload = action, activeUpload != nil { return }
        model.markup.surface?.finishCounterNote()
        model.markup.surface?.finishText()
        if model.markup.isCropping { model.markup.perform(.applyCrop) }
        guard model.canExport, !isExporting else { return }
        if case .upload = action {
            upload(action, model: model)
        } else {
            export { [weak self] image, scale in
                self?.close()
                self?.onEvent?(.deliver(image, scale: scale, action))
            }
        }
    }

    private func upload(_ action: ScreenshotOutputAction, model: ScreenshotStitchModel) {
        guard let onEvent else { return }
        model.commitCanvasDraft()
        let revision = model.editRevision
        let id = UUID()
        activeUpload = id
        export(failed: { [weak self] in
            if self?.activeUpload == id { self?.activeUpload = nil }
        }) { [weak self, weak model] image, scale in
            guard self?.activeUpload == id else { return }
            // Uploads can outlive this editor. Only close the unchanged session that requested the upload.
            onEvent(.deliver(image, scale: scale, action, completion: { [weak self, weak model] success in
                guard let self, let model, model === self.model, self.activeUpload == id else { return }
                self.activeUpload = nil
                if success, model.editRevision == revision, model.pendingCount == 0,
                   model.canvasDraft == ScreenshotStitchModel.CanvasDraft(), !model.isAdjustingCanvas,
                   !model.markup.editor.isDragging, !model.markup.isCropping, !model.markup.isTyping,
                   model.markup.surface?.isEditingCounterNote != true, !self.isExporting, !model.markup.asksToClose {
                    self.close()
                }
            }))
        }
    }

    /// Joins the picked images; back to picking when none of them could be read.
    private func stitchPicked() {
        guard let model, picker.isActive, !picker.picked.isEmpty else { return }
        model.arrange(picker.slots()) { [weak self, weak model] failures in
            guard let self, let model, model === self.model, failures > 0 else { return }
            onEvent?(.notice(.imageUnreadable))
            if model.isEmpty, model.pendingCount == 0, !picker.isActive { picker.begin(items: []) }
        }
        picker.end()
    }

    /// Adds image files: to the list while images are picked, or else to the strip once they are loaded.
    func add(_ urls: [URL]) {
        guard let model else { return }
        let urls = urls.filter(ScreenshotImageLoader.isImage)
        guard !urls.isEmpty else { return }
        if picker.isActive {
            picker.add(urls) { [weak self] unreadable, overflow in
                self?.notify(unreadable: unreadable, overflow: overflow)
            }
            return
        }
        work = Task { [weak self, weak model] in
            let images = await Task.detached(priority: .userInitiated) {
                urls.compactMap { try? ScreenshotImageLoader.load($0) }
            }.value
            guard let self, let model, model === self.model, !Task.isCancelled else { return }
            let added = model.add(images)
            self.notify(unreadable: urls.count - images.count, overflow: images.count - added)
        }
    }

    private func notify(unreadable: Int, overflow: Int) {
        if unreadable > 0 {
            onEvent?(.notice(.imageUnreadable))
        } else if overflow > 0 {
            onEvent?(.notice(.stitchFull))
        }
    }

    private func export(failed: (() -> Void)? = nil, _ deliver: @escaping (CGImage, CGFloat) -> Void) {
        guard let model else { return }
        isExporting = true
        work = Task { [weak self, weak model] in
            let result = await model?.export()
            guard let self, let model, model === self.model, !Task.isCancelled else { return }
            self.isExporting = false
            guard let result else {
                failed?()
                self.onEvent?(.notice(.failed))
                return
            }
            deliver(result.image, result.scale)
        }
    }

    // MARK: Panel

    private func makePanel(model: ScreenshotStitchModel, on screen: CGRect) -> ScreenshotStitchPanel {
        let frame = ScreenCaptureGeometry.flipped(screen, primaryDisplayHeight: primaryDisplayHeight())
        let visible = NSScreen.screens.first { $0.frame.intersects(frame) }?.visibleFrame ?? frame
        let size = ScreenshotStitchView.size(for: visible.size)
        let rect = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                          width: size.width, height: size.height)
        let panel = ScreenshotStitchPanel(contentRect: rect)
        panel.title = L("screenshot.stitch.title")
        panel.delegate = self
        model.markup.uploadTargets = { [weak self] in self?.uploadTargets() ?? [] }
        model.markup.onDeliver = { [weak self] action in self?.deliver(action) }
        model.markup.onClose = { [weak self] in self?.requestClose() }
        model.markup.onDiscard = { [weak self] in self?.close() }
        model.markup.onOpenImageHostSettings = { [weak self] in self?.onEvent?(.openImageHostSettings) }
        panel.handleKey = { [weak picker, weak model, weak panel] event in
            guard let model, picker?.isActive == false || model.markup.asksToClose else { return false }
            return model.markup.handleKey(event, typingInField: panel?.firstResponder is NSTextView)
        }
        let host = ScreenshotStitchHostingView(rootView: AnyView(ScreenshotStitchView(
            model: model, picker: picker, panelSize: nil,
            perform: { [weak self] in self?.perform($0) }
        ).screenshotAppearance()))
        // The panel sets the size: left to itself the hosting view would add the title bar's height to it.
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(rect, display: false)
        quickLook = picker.$isQuickLooking.sink { [weak panel] isOpen in
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                panel?.standardWindowButton(button)?.isHidden = isOpen
            }
        }
        return panel
    }

    private static func runOpenPanel(_ completion: @escaping ([URL]) -> Void) {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.canChooseDirectories = false
        open.allowedContentTypes = ScreenshotImageLoader.contentTypes
        open.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        open.begin { response in completion(response == .OK ? open.urls : []) }
    }
}

/// Takes the first click while the panel is not key, so a drag on a thumbnail or an edge handle starts at once
/// instead of only bringing the panel forward, as the editor's canvas does.
final class ScreenshotStitchHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
}

/// A standard window with custom title bar alignment and editor shortcuts.
final class ScreenshotStitchPanel: NSWindow {
    var handleKey: ((NSEvent) -> Bool)?
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        minSize = ScreenshotStitchView.minimumSize
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        // Only the header moves the panel: a movable background would take the drags that reorder thumbnails
        // and trim images.
        isMovableByWindowBackground = false
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        identifier = NSUserInterfaceItemIdentifier("screenshot.stitch")
    }

    /// Where the window buttons begin.
    static let buttonInset: CGFloat = 14

    /// Levels the window buttons with the header's title: AppKit centers them in its own, shorter title bar and
    /// puts them back whenever it lays that out again.
    func centerWindowButtons() {
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap(standardWindowButton)
        guard let first = buttons.first, let container = first.superview?.superview,
              let frame = container.superview?.bounds else { return }
        let height = ScreenshotStitchMetrics.headerHeight
        let wanted = NSRect(x: 0, y: frame.height - height, width: frame.width, height: height)
        if container.frame != wanted { container.frame = wanted }
        let shift = Self.buttonInset - first.frame.minX
        for button in buttons {
            let origin = NSPoint(x: button.frame.minX + shift, y: ((height - button.frame.height) / 2).rounded())
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    override func update() {
        super.update()
        centerWindowButtons()
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        centerWindowButtons()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown || event.type == .keyUp, handleKey?(event) == true { return }
        super.sendEvent(event)
    }
}
