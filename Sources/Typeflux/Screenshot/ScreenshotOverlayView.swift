// swiftlint:disable file_length
import AppKit
import QuartzCore
import SwiftUI

/// Canvas clipboard shortcuts accept the Mac modifier and the Control equivalent.
enum ScreenshotAnnotationClipboardCommand {
    case cut, copy, paste

    init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        let chord = modifiers.intersection([.command, .control, .option, .shift])
        guard chord == .command || chord == .control else { return nil }
        switch keyCode {
        case ScreenshotOverlayView.Key.keyX: self = .cut
        case ScreenshotOverlayView.Key.keyC: self = .copy
        case ScreenshotOverlayView.Key.keyV: self = .paste
        default: return nil
        }
    }
}

/// One display's frozen image with the framing and editing interface over it. The image
/// sits in a layer as it is, never redrawn; annotations are drawn by a canvas view clipped
/// to the region, and the outline, handles, labels and loupe by a transparent view above
/// it. Framing geometry lives in `ScreenshotSelection`, editing in `ScreenshotAnnotationEditor`.
@MainActor
final class ScreenshotOverlayView: NSView {
    enum Key {
        static let returnKey: UInt16 = 36
        static let enter: UInt16 = 76
        static let escape: UInt16 = 53
        static let tab: UInt16 = 48
        static let space: UInt16 = 49
        static let keyA: UInt16 = 0
        static let keyS: UInt16 = 1
        static let keyX: UInt16 = 7
        static let keyV: UInt16 = 9
        static let keyC: UInt16 = 8
        static let keyF: UInt16 = 3
        static let keyZ: UInt16 = 6
        static let delete: UInt16 = 51
        static let forwardDelete: UInt16 = 117
        static let arrowLeft: UInt16 = 123
        static let arrowRight: UInt16 = 124
        static let arrowDown: UInt16 = 125
        static let arrowUp: UInt16 = 126
    }

    let display: ScreenSnapshot.Display
    private(set) var selection: ScreenshotSelection
    var onOperation: (String) -> Void {
        get { editor.onOperation }
        set { editor.onOperation = newValue }
    }
    private(set) var editor: ScreenshotAnnotationEditor
    /// Keeps each tool's style for the next screenshot.
    private let toolStyles: ScreenshotToolStyleStore
    /// The styles last written to or read from the store, so a display that is not being marked
    /// up never writes its old styles over the ones just picked on another display.
    private var syncedStyles: ScreenshotToolStyles
    /// The color button's panel is open.
    private(set) var showsColorPanel = false
    /// The eyedropper is on: the next click takes the color under the pointer.
    private(set) var isPickingColor = false
    private(set) var showsMoreMenu = false
    /// The upload menu and the questions asked before an upload.
    private(set) var uploadFlow = ScreenshotUploadFlow()
    /// The image hosts the upload menu offers; set by the controller, read once per screenshot.
    var uploadTargets: () -> [ScreenshotUploadTarget] = { [] }
    private lazy var targets: [ScreenshotUploadTarget] = uploadTargets()
    /// How far the toolbar was dragged from its place, for the rest of this screenshot.
    private(set) var toolbarOffset: CGSize = .zero
    /// The offset when the current drag of the grip began.
    private var toolbarDragStart: CGSize?
    /// Space is held: dragging moves the region instead of growing it.
    private(set) var spaceHeld = false
    private var shiftHeld: Bool

    enum Activation {
        case active, selectionOnAnotherDisplay, blocked
    }

    var onActivate: ((ScreenshotOverlayView, _ transferSelection: Bool) -> Activation)?
    /// Events in this display's own coordinates; the controller converts them.
    var onEvent: ((ScreenshotOverlayView, LocalEvent) -> Void)?

    enum LocalEvent: Equatable {
        case committed
        /// Use the region with these annotations, all in this display's points.
        case finish(ScreenshotOutputAction, CGRect, [ScreenshotAnnotation] = [])
        /// Capture the region again while it scrolls, in this display's points.
        case scroll(CGRect)
        case colorPicked(String)
        case cancelled
        case openImageHostSettings
    }

    private let imageLayer = CALayer()
    private let dimLayers = (0 ..< 4).map { _ in CALayer() }
    private var lastDimmedHighlight: CGRect?
    private var hasUpdatedDimLayers = false
    private var pendingVisualRefresh: Timer?
    private var lastVisualRefresh: CFTimeInterval = 0
    static func refreshInterval(maximumFramesPerSecond: Int) -> CFTimeInterval {
        1.0 / Double(max(60, maximumFramesPerSecond))
    }
    private var visualRefreshInterval: CFTimeInterval {
        Self.refreshInterval(maximumFramesPerSecond: window?.screen?.maximumFramesPerSecond ?? 60)
    }
    let backgroundTransition = ScreenshotBackgroundRemovalTransition()
    private var previewRegion: CGRect?
    private var previewResult: CGImage?
    private let canvas: ScreenshotAnnotationCanvasView
    private let chrome: ScreenshotOverlayChromeView
    let toolbarModel = ScreenshotEditorToolbarModel()
    let beautificationPanel = ScreenshotBeautificationPanel()
    private(set) var toolbar: ScreenshotToolbarHostingView?
    /// The field for typing a text annotation, while one is typed.
    private(set) var textView: ScreenshotAnnotationTextView?
    private var textOrigin: CGPoint = .zero
    private var counterNotes: ScreenshotCounterNoteControls?
    let backgroundRemoval: ScreenshotBackgroundRemovalState
    let mosaicPreparation = ScreenshotMosaicPreparation()
    private let textMeasurer: (any ScreenshotTextHeightMeasuring)?
    /// Finds sensitive text once a region is chosen and keeps the panel that suggests mosaics.
    let sensitiveInfo: ScreenshotSensitiveInfoController

    /// Room around the toolbar for its shadow.
    static let toolbarShadowInset: CGFloat = 18

    init(display: ScreenSnapshot.Display, windows: [ScreenSnapshot.Window],
         initialModifierFlags: NSEvent.ModifierFlags = [],
         backgroundProcessor: ScreenshotBackgroundRemovalState.Processor? = nil,
         textMeasurer: (any ScreenshotTextHeightMeasuring)? = nil,
         sensitiveScanner: (any ScreenshotSensitiveInfoScanning)? = nil,
         toolStyles: ScreenshotToolStyleStore = ScreenshotToolStyleStore()) {
        backgroundRemoval = backgroundProcessor.map { ScreenshotBackgroundRemovalState(process: $0) } ?? ScreenshotBackgroundRemovalState()
        self.display = display
        shiftHeld = initialModifierFlags.contains(.shift)
        self.textMeasurer = textMeasurer
        self.toolStyles = toolStyles
        syncedStyles = toolStyles.styles
        editor = ScreenshotAnnotationEditor(toolStyles: toolStyles.styles)
        sensitiveInfo = ScreenshotSensitiveInfoController(scanner: sensitiveScanner)
        selection = ScreenshotSelection(displayFrame: display.frame, scale: display.scale, windows: windows)
        let bounds = CGRect(origin: .zero, size: display.frame.size)
        canvas = ScreenshotAnnotationCanvasView(frame: bounds, source: display.image)
        chrome = ScreenshotOverlayChromeView(frame: bounds)
        super.init(frame: bounds)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        imageLayer.contents = display.image
        imageLayer.contentsGravity = .resize
        imageLayer.frame = bounds
        layer?.addSublayer(imageLayer)
        for dimLayer in dimLayers {
            dimLayer.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
            layer?.addSublayer(dimLayer)
        }
        canvas.autoresizingMask = [.width, .height]
        addSubview(backgroundTransition)
        addSubview(canvas)
        chrome.autoresizingMask = [.width, .height]
        addSubview(chrome)
        editor.preparesMosaicGeometry = textMeasurer != nil
        mosaicPreparation.onChange = { [weak self] in self?.refresh() }
        toolbarModel.onAction = { [weak self] action in self?.perform(action) }
        backgroundTransition.onFinish = { [weak self] in self?.refresh() }
        backgroundRemoval.onChange = { [weak self] in self?.refresh() }
        connectSensitiveInfo()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    /// Lets go of the frozen image as soon as the overlay closes.
    func releaseImage() {
        pendingVisualRefresh?.invalidate()
        pendingVisualRefresh = nil
        beautificationPanel.dismiss()
        counterNotes?.close()
        counterNotes?.hidePreview()
        backgroundTransition.cancel()
        previewResult = nil
        backgroundRemoval.reset()
        mosaicPreparation.retire()
        editor.cancelGeometry()
        sensitiveInfo.cancel()
        imageLayer.contents = nil
        canvas.releaseImage()
    }

    // MARK: Mouse

    override func mouseMoved(with event: NSEvent) { pointerMoved(to: location(of: event)) }
    override func mouseExited(with event: NSEvent) {
        selection.pointerExited()
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        mouseDown(at: location(of: event), clickCount: event.clickCount, shift: event.modifierFlags.contains(.shift))
    }

    override func mouseDragged(with event: NSEvent) {
        mouseDragged(to: location(of: event), shift: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) {
        mouseUp(at: location(of: event), shift: event.modifierFlags.contains(.shift))
    }
    override func rightMouseDown(with event: NSEvent) { onEvent?(self, .cancelled) }

    func pointerMoved(to point: CGPoint) {
        selection.pointerMoved(to: point)
        updateCursor(at: point)
        if chrome.model.pointer == nil && showsLoupe {
            refresh()
        } else {
            scheduleVisualRefresh()
        }
    }

    func mouseDown(at point: CGPoint, clickCount: Int, shift: Bool = false) {
        let activation = onActivate?(self, false) ?? .active
        guard activation != .blocked else { return }
        let requiresDrag = selection.rect != nil || activation == .selectionOnAnotherDisplay
        endTextEditing()
        endCounterNoteEditing()
        if isPickingColor {
            pickColor(at: point)
            return
        }
        if let crop = selection.rect, !selection.isDragging {
            if clickCount >= 2, crop.contains(point), let counter = editor.document.hit(at: point),
               counter.tool == .counter {
                beginCounterNoteEditing(counter.id)
                return
            }
            let cropHit = selection.hit(at: point)
            switch editor.mouseDown(at: point, clickCount: clickCount, crop: crop, cropHit: cropHit) {
            case .handled:
                refresh()
                return
            case let .beginText(origin):
                beginTextEditing(at: origin, text: "", fontSize: editor.style.fontSize,
                                 style: editor.style)
                refresh()
                return
            case let .editText(id):
                if let annotation = editor.document.annotation(id: id), let editable = annotation.editableText {
                    beginTextEditing(at: editable.origin, text: editable.text, fontSize: editable.fontSize,
                                     style: annotation.style)
                }
                refresh()
                return
            case .ignored:
                // Once marking has started, a press outside keeps the region instead of framing a new one.
                if cropHit == .outside, isAnnotating {
                    refresh()
                    return
                }
            }
        }
        if selection.mouseDown(at: point, clickCount: clickCount, requiresDrag: requiresDrag) == .confirmed, let rect = selection.rect {
            mosaicPreparation.cancel(); editor.cancelGeometry()
            onEvent?(self, .finish(.copy, rect, editor.document.annotations))
            return
        }
        refresh()
        if selection.isDragging { lastVisualRefresh = 0 }
    }

    func mouseDragged(to point: CGPoint, shift: Bool = false) {
        if editor.isDragging {
            editor.mouseDragged(to: point, shift: shift)
            refresh()
        } else {
            let wasDragging = selection.isDragging
            _ = selection.mouseDragged(to: point, movesSelection: spaceHeld)
            if wasDragging != selection.isDragging {
                refresh()
            } else {
                scheduleVisualRefresh()
            }
        }
    }

    func mouseUp(at point: CGPoint, shift: Bool = false) {
        if editor.isDragging {
            editor.mouseUp(at: point, shift: shift)
            beginCalloutText()
        } else if selection.mouseUp(at: point) == .committed {
            _ = onActivate?(self, true)
            scanForSensitiveInfo()
            onEvent?(self, .committed)
        }
        updateCursor(at: point)
        refresh()
    }

    /// Editing has started: the region stays put, including its beautification settings.
    var isAnnotating: Bool {
        editor.tool != nil || !editor.document.isEmpty || editor.beautification.isEnabled
            || backgroundRemoval.image != nil || backgroundRemoval.isProcessing
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if !handleKeyDown(event.keyCode, modifiers: event.modifierFlags, isRepeat: event.isARepeat) {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        handleKeyUp(event.keyCode)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // While typing, ⌘C, ⌘A, ⌘Z and the like belong to the text field.
        if let textView { return textView.commitIfRequested(event) }
        if let counterNotes, counterNotes.editingID != nil {
            guard event.type == .keyDown, !counterNotes.hasMarkedText else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .control, .shift, .option])
            if event.keyCode == Key.keyS, modifiers == .command {
                finish(.save)
                return true
            }
            if [Key.returnKey, Key.enter].contains(event.keyCode), modifiers == .option {
                finish(.copyAndSave)
                return true
            }
            return false
        }
        guard event.type == .keyDown,
              event.modifierFlags.contains(.command) || ScreenshotAnnotationClipboardCommand(
                  keyCode: event.keyCode, modifiers: event.modifierFlags) != nil else { return false }
        return handleKeyDown(event.keyCode, modifiers: event.modifierFlags, isRepeat: event.isARepeat)
    }

    override func flagsChanged(with event: NSEvent) {
        handleFlagsChanged(event.modifierFlags)
    }

    /// - Returns: whether the key meant something here.
    @discardableResult
    func handleKeyDown(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isRepeat: Bool = false) -> Bool {
        guard textView == nil, counterNotes?.editingID == nil else { return false }
        let command = modifiers.contains(.command)
        if let clipboard = ScreenshotAnnotationClipboardCommand(keyCode: keyCode, modifiers: modifiers) {
            if let region = selection.rect, !selection.isDragging,
               editor.handleClipboard(clipboard, in: region, isRepeat: isRepeat) {
                refresh()
            } else if clipboard == .copy, command, !isRepeat {
                finish(.copy)
            }
            return true
        }
        let plainKey = modifiers.intersection([.command, .option, .control, .shift]).isEmpty
        if handleUploadKey(keyCode, modifiers: modifiers) { return true }
        if handleEditingKey(keyCode, modifiers: modifiers) { return true }
        if let offset = Self.nudgeOffset(for: keyCode, modifiers: modifiers) {
            nudge(offset)
            return true
        }
        switch keyCode {
        case Key.escape where isPickingColor:
            isPickingColor = false
            refresh()
        case Key.escape:
            onEvent?(self, .cancelled)
        case Key.returnKey where modifiers.contains(.option), Key.enter where modifiers.contains(.option):
            finish(.copyAndSave)
        case Key.returnKey where plainKey, Key.enter where plainKey:
            finish(.copy)
        case Key.keyF where !command && selection.rect != nil:
            finish(.pin)
        case Key.keyS where command:
            finish(.save)
        case Key.keyA where command:
            selectAll()
        case Key.keyS where !command && selection.rect != nil:
            startScrollCapture()
        case Key.space where !plainKey:
            return false
        case Key.space where selection.rect != nil && !selection.isDragging && !editor.isDragging:
            if !isRepeat { finish(.save) }
        case Key.space:
            spaceHeld = true
        default:
            return false
        }
        return true
    }

    /// Tool letters, undo and redo, delete, and arrows on a selected annotation; only once a region is chosen.
    private func handleEditingKey(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard selection.rect != nil, !selection.isDragging else { return false }
        let command = modifiers.contains(.command)
        let plainKey = modifiers.intersection([.command, .option, .control, .shift]).isEmpty
        let handled: Bool
        if keyCode == Key.tab, plainKey, let selected = editor.selected, selected.tool == .counter {
            if !editor.isDragging { beginCounterNoteEditing(selected.id) }
            return true
        } else if keyCode == Key.keyZ, command {
            if modifiers.contains(.shift) { editor.redo() } else { editor.undo() }
            handled = true
        } else if keyCode == Key.delete || keyCode == Key.forwardDelete, !command {
            editor.deleteSelected()
            handled = true
        } else if plainKey, let tool = ScreenshotAnnotationTool(keyCode: keyCode) {
            editor.selectTool(tool)
            handled = true
        } else if plainKey, editor.handleStyleKey(keyCode) {
            handled = true
        } else if editor.selected != nil, let offset = Self.nudgeOffset(for: keyCode, modifiers: modifiers) {
            editor.nudgeSelected(by: offset)
            handled = true
        } else {
            handled = false
        }
        if handled { refresh() }
        return handled
    }

    /// Arrow keys move the region one point, or ten with ⇧.
    static func nudgeOffset(for keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> CGSize? {
        let step = modifiers.contains(.shift) ? ScreenshotSelection.largeNudgeStep : ScreenshotSelection.nudgeStep
        switch keyCode {
        case Key.arrowLeft: return CGSize(width: -step, height: 0)
        case Key.arrowRight: return CGSize(width: step, height: 0)
        case Key.arrowUp: return CGSize(width: 0, height: -step)
        case Key.arrowDown: return CGSize(width: 0, height: step)
        default: return nil
        }
    }

    func handleKeyUp(_ keyCode: UInt16) {
        if keyCode == Key.space { spaceHeld = false }
    }

    /// ⇧ pressed alone while the loupe shows copies the color under the pointer.
    func handleFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        let shift = flags.contains(.shift)
        defer { shiftHeld = shift }
        guard shift, !shiftHeld,
              flags.isDisjoint(with: [.command, .option, .control, .function]),
              showsLoupe, let hex = pickedColor?.hex else { return }
        onEvent?(self, .colorPicked(hex))
    }

    /// ⌘A chooses the whole display.
    func selectAll() {
        guard onActivate?(self, true) != .blocked else { return }
        _ = selection.selectAll()
        scanForSensitiveInfo()
        onEvent?(self, .committed)
        refresh()
    }

    /// This display is about to be marked up: it takes the styles picked on another display.
    func adoptStoredStyles() {
        guard toolStyles.styles != syncedStyles else { return }
        editor.replaceToolStyles(toolStyles.styles)
        syncedStyles = toolStyles.styles
        refresh()
    }

    /// Another display took the selection.
    func clearSelection() {
        endCounterNoteEditing()
        selection.clear()
        refresh()
    }

    private func nudge(_ offset: CGSize) {
        if selection.nudge(by: offset) == .changed { refresh() }
    }

    /// Capturing again would drop the current edits, so it is only offered before editing.
    var canScrollCapture: Bool {
        editor.document.isEmpty && textView == nil && !editor.beautification.isEnabled
            && backgroundRemoval.image == nil && !backgroundRemoval.isProcessing
    }

    /// S or the toolbar button: hands the region over to a scrolling capture.
    func startScrollCapture() {
        guard canScrollCapture, let rect = selection.rect, !selection.isDragging, !editor.isDragging else { return }
        onEvent?(self, .scroll(rect))
    }

    /// Uses the region as the toolbar or a key would; nothing happens while it is being dragged.
    func finish(_ action: ScreenshotOutputAction) {
        endTextEditing()
        endCounterNoteEditing()
        guard !backgroundRemoval.isProcessing else { return }
        guard let rect = selection.rect, !selection.isDragging, !editor.isDragging else { return }
        mosaicPreparation.cancel(); editor.cancelGeometry()
        onEvent?(self, .finish(action, rect, editor.document.annotations))
    }

    // MARK: Toolbar

    func perform(_ action: ScreenshotEditorToolbarModel.Action) {
        if !action.keepsTextEditing { endTextEditing() }
        endCounterNoteEditing()
        switch action {
        case .beautify:
            presentBeautification()
            return
        case .toggleBackgroundRemoval:
            guard ScreenshotBackgroundRemoval.isSupported, !selection.isDragging, !editor.isDragging,
                  let rect = selection.rect,
                  let source = try? ScreenshotImageExporter.crop(display, to: rect.offsetBy(dx: display.frame.minX, dy: display.frame.minY)) else { return }
            backgroundRemoval.toggle(source: source)
        case .toggleColorPanel:
            showsColorPanel.toggle()
            isPickingColor = false
        case .pickColor: isPickingColor.toggle()
        case .cancel: onEvent?(self, .cancelled)
        case .save: finish(.save)
        case .copy: finish(.copy)
        case .copyAndSave: finish(.copyAndSave)
        case .pin: finish(.pin)
        case let .followUp(followUp): finish(.followUp(followUp))
        case .scrollCapture: startScrollCapture()
        case .record:
            if canScrollCapture { finish(.record) }
        case .toggleMoreMenu:
            showsMoreMenu.toggle()
            showsColorPanel = false
            uploadFlow.dismiss()
        case let .upload(hostID):
            showsMoreMenu = false
            runUpload(uploadFlow.request(hostID, targets: targets, uncovered: uncoveredSensitiveCount))
        case .toggleUploadMenu:
            showsMoreMenu = false
            showsColorPanel = false
            targets = uploadTargets()
            uploadFlow.toggleMenu(targets: targets)
        case let .confirmUpload(redact):
            runUpload(uploadFlow.confirm(redact: redact))
        case .dismissUploadPrompt:
            uploadFlow.dismiss()
        case .openImageHostSettings:
            runUpload(uploadFlow.openSettings())
        case .toggleSensitivePanel:
            sensitiveInfo.setPanelShown(!sensitiveInfo.isPanelShown)
            showsMoreMenu = false
        case let .dragToolbar(translation, ended):
            let start = toolbarDragStart ?? toolbarOffset
            toolbarOffset = CGSize(width: start.width + translation.width, height: start.height + translation.height)
            toolbarDragStart = ended ? nil : start
            // Moving the toolbar is not editing: keys stay where they were.
            refresh()
            return
        case .toggleToolbarPlacement:
            editor.apply(action)
            toolbarOffset = .zero
            showsMoreMenu = false
        case .resetStyles:
            editor.apply(action)
            showsMoreMenu = false
        default:
            editor.apply(action)
            // A swatch is the choice: the panel closes, as a menu would.
            if case .color = action { showsColorPanel = false }
        }
        // Keys go back to the overlay after a click on the toolbar.
        if let textView, let style = editor.shownStyle, let size = editor.shownSize {
            textView.apply(style: style, fontSize: size)
        }
        window?.makeFirstResponder(textView ?? self)
        refresh()
    }

    private func presentBeautification() {
        guard let rect = selection.rect, !selection.isDragging, !editor.isDragging,
              !backgroundRemoval.isProcessing, let window else { return }
        let foreground = backgroundRemoval.image
        let local = ScreenSnapshot.Display(id: display.id, frame: foreground == nil ? bounds : rect,
                                           scale: display.scale, image: foreground ?? display.image)
        mosaicPreparation.cancel()
        editor.cancelGeometry()
        do {
            let annotations = editor.document.annotations
            let base = try ScreenshotRenderer.render(local, crop: rect, annotations: annotations)
            let original = ScreenSnapshot.Display(id: display.id, frame: bounds, scale: display.scale, image: display.image)
            let image = try ScreenshotCounterNoteLayout.append(to: base, source: original, crop: rect,
                                                               notes: ScreenshotCounterNote.entries(in: annotations, crop: rect))
            beautificationPanel.present(source: image, scale: display.scale, settings: editor.beautification,
                                         over: window) { [weak self] settings in
                self?.perform(.beautification(settings))
            }
        } catch {
            NSSound.beep()
        }
    }

    // MARK: Text

    private func beginTextEditing(at origin: CGPoint, text: String, fontSize: CGFloat,
                                  style: ScreenshotAnnotationStyle) {
        let width = editor.selected?.textWrapWidth ?? max(fontSize, (selection.rect ?? bounds).maxX - origin.x)
        let input = ScreenshotAnnotationTextView(text: text, at: origin, width: width, style: style, fontSize: fontSize)
        input.onCommit = { [weak self] in self?.endTextEditing() }
        input.onCancel = { [weak self] in self?.cancelTextEditing() }
        textOrigin = origin
        textView = input
        addSubview(input, positioned: .below, relativeTo: chrome)
        window?.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    }

    /// Commits the text being typed, if any.
    func endTextEditing() {
        guard let field = textView else { return }
        textView = nil
        field.removeFromSuperview()
        editor.commitText(field.string, at: textOrigin, wrapWidth: field.wrapWidth)
        window?.makeFirstResponder(self)
        refresh()
    }

    /// Esc while typing: drops the new text, or keeps the edited one as it was.
    func cancelTextEditing() {
        guard let field = textView else { return }
        textView = nil
        field.removeFromSuperview()
        editor.cancelText()
        window?.makeFirstResponder(self)
        refresh()
    }

    /// A callout was just drawn: type its text in its box.
    private func beginCalloutText() {
        guard textView == nil, let callout = editor.calloutDraft, let editable = callout.editableText else { return }
        beginTextEditing(at: editable.origin, text: "", fontSize: editable.fontSize,
                         style: callout.style)
    }

    // MARK: Mosaic

    private func prepareMosaicGeometry() {
        guard let textMeasurer else { return }
        let crop: CGRect? = selection.rect
        let image = display.image, bounds = self.bounds
        mosaicPreparation.update(editor: editor, region: crop, prepare: { mosaic in
            guard let crop else { throw CancellationError() }
            return try await ScreenshotMosaicPreparation.prepare(mosaic, crop: crop, image: image,
                bounds: bounds, measurer: textMeasurer)
        }, commit: { [weak self] id, geometry in
            guard let self else { return }
            self.editor.completeGeometry(id, geometry: geometry)
            self.refresh()
        })
    }

    // MARK: Drawing

    /// The loupe and guides help aim, so they show until a region is chosen, while one is drawn,
    /// and while the eyedropper is on.
    var showsLoupe: Bool {
        selection.pointer != nil && (selection.rect == nil || selection.isDragging || isPickingColor)
    }

    /// The eyedropper's click: the color under the pointer becomes the color.
    private func pickColor(at point: CGPoint) {
        isPickingColor = false
        showsColorPanel = false
        let pixel = ScreenshotMagnifier.pixel(at: point, displaySize: bounds.size, imageSize: display.pixelSize)
        if let rgb = ScreenshotMagnifier.color(of: display.image, at: pixel) {
            editor.setColor(ScreenshotAnnotationStyle.Color(rgb))
        }
        refresh()
    }

    var pickedColor: ScreenshotMagnifier.RGB? {
        guard let pointer = selection.pointer else { return nil }
        let pixel = ScreenshotMagnifier.pixel(at: pointer, displaySize: bounds.size, imageSize: display.pixelSize)
        return ScreenshotMagnifier.color(of: display.image, at: pixel)
    }

    /// Pointer events can arrive faster than the display needs new frames. Keep the
    /// latest geometry and draw it once per frame; mouse-up still flushes immediately.
    private func scheduleVisualRefresh() {
        let elapsed = CACurrentMediaTime() - lastVisualRefresh
        if elapsed >= visualRefreshInterval {
            refresh()
            return
        }
        guard pendingVisualRefresh == nil else { return }
        let delay = visualRefreshInterval - elapsed
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pendingVisualRefresh = nil
                self?.refresh()
            }
        }
        pendingVisualRefresh = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Four solid layers cover the area outside the selection without rasterizing a
    /// full-display even-odd shape every time the pointer moves.
    static func dimFrames(in bounds: CGRect, around highlighted: CGRect?) -> [CGRect] {
        guard let highlighted else { return [bounds, .zero, .zero, .zero] }
        let hole = highlighted.intersection(bounds)
        guard !hole.isNull, !hole.isEmpty else { return [bounds, .zero, .zero, .zero] }
        return [
            CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: hole.minY - bounds.minY),
            CGRect(x: bounds.minX, y: hole.maxY, width: bounds.width, height: bounds.maxY - hole.maxY),
            CGRect(x: bounds.minX, y: hole.minY, width: hole.minX - bounds.minX, height: hole.height),
            CGRect(x: hole.maxX, y: hole.minY, width: bounds.maxX - hole.maxX, height: hole.height)
        ]
    }

    private func updateDimLayers() {
        let highlighted = selection.highlighted
        guard !hasUpdatedDimLayers || highlighted != lastDimmedHighlight else { return }
        hasUpdatedDimLayers = true
        lastDimmedHighlight = highlighted
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer, frame) in zip(dimLayers, Self.dimFrames(in: bounds, around: highlighted)) {
            layer.frame = frame
        }
        CATransaction.commit()
    }

    func refresh() {
        pendingVisualRefresh?.invalidate()
        pendingVisualRefresh = nil
        lastVisualRefresh = CACurrentMediaTime()
        let framing = selection.isDragging && !editor.isDragging
        if toolbar == nil, backgroundRemoval.region == nil, editor.document.isEmpty, !editor.isDragging, editor.tool == nil,
           textView == nil, backgroundRemoval.image == nil, !backgroundRemoval.isProcessing,
           selection.rect == nil || framing {
            updateDimLayers()
            updateChrome()
            toolbar?.isHidden = true
            return
        }
        // A moving frame has no committed region. Retire any old preview once,
        // then leave image processing and toolbar layout until the drag ends.
        let region = framing && selection.rect != backgroundRemoval.region ? nil : selection.rect
        backgroundRemoval.updateRegion(region)
        if previewRegion != region {
            backgroundTransition.cancel()
            previewResult = nil
            previewRegion = region
        }
        let result = backgroundRemoval.image
        if result !== previewResult {
            if let result, let rect = selection.rect,
               let original = try? ScreenshotImageExporter.crop(display, to: rect.offsetBy(
                   dx: display.frame.minX, dy: display.frame.minY)) {
                backgroundTransition.show(result, original: original, in: rect)
            } else {
                backgroundTransition.restore()
            }
            previewResult = result
        }
        canvas.suppressesBackgroundPreview = backgroundTransition.isTransitioning
        canvas.backgroundRemovedImage = result
        if framing {
            if mosaicPreparation.state == .preparing { mosaicPreparation.cancel() }
        } else {
            prepareMosaicGeometry()
        }
        updateDimLayers()
        let selected = editor.editingTextID == nil ? editor.selected : nil
        if !framing || !editor.document.isEmpty {
            canvas.model = ScreenshotAnnotationCanvasView.Model(crop: selection.rect,
                                                                annotations: editor.visibleAnnotations,
                                                                selection: selected?.frame,
                                                                handles: editor.selectionHandles,
                                                                bendHandle: editor.bendHandle)
        }
        if framing {
            toolbar?.isHidden = true
            counterNotes?.hidePreview()
        } else {
            refreshToolbar()
        }
        updateChrome()
        layOutSensitiveInfo()
        if editor.toolStyles != syncedStyles {
            toolStyles.styles = editor.toolStyles
            syncedStyles = editor.toolStyles
        }
    }

    private func updateChrome() {
        var sizeLabel = selection.sizeLabel
        if !selection.isDragging, let label = sizeLabel, let rect = selection.rect,
           let height = counterNotes?.exportHeight, height > 0 {
            let width = Int((rect.width * display.scale).rounded())
            let outputHeight = Int((rect.height * display.scale).rounded()) + Int(ceil(height * display.scale))
            sizeLabel = label + " · " + L("screenshot.counterNote.exportSize", width, outputHeight)
        }
        chrome.model = ScreenshotOverlayChromeView.Model(
            selection: selection.rect,
            hovered: selection.rect == nil ? selection.hovered : nil,
            handles: selection.rect != nil && !selection.isDragging,
            sizeLabel: sizeLabel,
            pointer: showsLoupe ? selection.pointer : nil,
            loupe: showsLoupe ? loupe() : nil
        )
    }

    private func refreshToolbar() {
        // A selected mark shows its own options; changing them restyles it.
        var state = ScreenshotEditorToolbarModel.State(editor: editor, showsColorPanel: showsColorPanel,
                                                       isPickingColor: isPickingColor,
                                                       canScrollCapture: canScrollCapture,
                                                       showsMoreMenu: showsMoreMenu,
                                                       canShowSensitivePanel: sensitiveInfo.hasFindings,
                                                       showsSensitivePanel: sensitiveInfo.isPanelShown,
                                                       mosaicPreparation: mosaicPreparation.state)
        state.uploadTargets = uploadFlow.isActive || selection.rect != nil ? targets : []
        state.showsUploadMenu = uploadFlow.showsMenu
        state.uploadPrompt = uploadFlow.prompt
        state.showsBackgroundRemoval = true
        state.hasRemovedBackground = backgroundRemoval.image != nil
        state.isRemovingBackground = backgroundRemoval.isProcessing
        state.backgroundNoticeKey = backgroundRemoval.noticeKey
        toolbarModel.state = state
        guard let rect = selection.rect, !selection.isDragging else {
            toolbar?.isHidden = true
            counterNotes?.hidePreview()
            return
        }
        let host: ScreenshotToolbarHostingView
        if let toolbar {
            host = toolbar
            if host.shownState != state { host.rootView = toolbarView() }
        } else {
            host = ScreenshotToolbarHostingView(rootView: toolbarView())
            host.hitInset = Self.toolbarShadowInset
            addSubview(host)
            toolbar = host
        }
        host.shownState = state
        host.isHidden = false
        let inset = Self.toolbarShadowInset
        let fitting = host.fittingSize
        let content = CGSize(width: max(fitting.width - inset * 2, 0), height: max(fitting.height - inset * 2, 0))
        func placement(_ region: CGRect) -> CGRect {
            Self.toolbarFrame(placed: ScreenshotOverlayChromeView.toolbarFrame(
                for: region, size: content, in: bounds, prefersAbove: editor.toolStyles.prefersToolbarAbove
            ), offset: toolbarOffset, in: bounds)
        }
        let toolbarRegion = layoutCounterNotes(crop: rect, toolbarFrame: placement)
        host.frame = placement(toolbarRegion).insetBy(dx: -inset, dy: -inset)
    }

    /// The toolbar where it was placed, moved by the grip's offset and kept on the display.
    static func toolbarFrame(placed frame: CGRect, offset: CGSize, in bounds: CGRect) -> CGRect {
        var moved = frame.offsetBy(dx: offset.width, dy: offset.height)
        moved.origin.x = min(max(moved.minX, bounds.minX), max(bounds.maxX - moved.width, bounds.minX))
        moved.origin.y = min(max(moved.minY, bounds.minY), max(bounds.maxY - moved.height, bounds.minY))
        return moved
    }

    private func loupe() -> ScreenshotOverlayChromeView.Loupe? {
        guard let pointer = selection.pointer else { return nil }
        let pixel = ScreenshotMagnifier.pixel(at: pointer, displaySize: bounds.size, imageSize: display.pixelSize)
        let sample = ScreenshotMagnifier.sampleRect(around: pixel)
        let imageBounds = CGRect(x: 0, y: 0, width: display.image.width, height: display.image.height)
        let visible = sample.intersection(imageBounds)
        let image = visible.isNull ? nil : display.image.cropping(to: visible)
        // Where the visible part of the sample sits in the full 11 × 9 grid.
        let offset = CGPoint(x: visible.isNull ? 0 : visible.minX - sample.minX,
                             y: visible.isNull ? 0 : visible.minY - sample.minY)
        return .init(frame: ScreenshotMagnifier.frame(for: pointer, in: bounds), image: image, imageOffset: offset,
                     imageSize: visible.isNull ? .zero : visible.size,
                     coordinates: "\(Int(pointer.x)), \(Int(pointer.y))", color: pickedColor?.hex ?? "")
    }

    private func toolbarView() -> AnyView {
        AnyView(ScreenshotEditorToolbar(state: toolbarModel.state) { [weak self] in self?.toolbarModel.perform($0) }
            .padding(Self.toolbarShadowInset).screenshotAppearance())
    }

    private func updateCursor(at point: CGPoint) {
        if let toolbar, !toolbar.isHidden, toolbar.hitTest(point) != nil {
            NSCursor.pointingHand.set()
            return
        }
        updateCanvasCursor(at: point)
    }

    private func updateCanvasCursor(at point: CGPoint) {
        if isPickingColor {
            NSCursor.crosshair.set()
            return
        }
        if let crop = selection.rect, !selection.isDragging, crop.contains(point) {
            if editor.hit(at: point) != nil {
                NSCursor.pointingHand.set()
                return
            }
            if let tool = editor.tool, selection.hit(at: point) == .inside {
                (tool == .text ? NSCursor.iBeam : NSCursor.crosshair).set()
                return
            }
        }
        let cursor: NSCursor = switch selection.isDragging ? .outside : selection.hit(at: point) {
        case let .handle(handle):
            switch handle {
            case .left, .right: .resizeLeftRight
            case .top, .bottom: .resizeUpDown
            default: .crosshair
            }
        case .inside: .openHand
        case .outside: .crosshair
        }
        cursor.set()
    }

    private func location(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }
}

// MARK: - Uploading

extension ScreenshotOverlayView {
    /// Findings in the region that no mosaic covers yet.
    var uncoveredSensitiveCount: Int {
        sensitiveInfo.uncoveredCount(in: selection.rect)
    }

    /// U, ⇧U, and the keys of the upload menu and its questions; only once a region is chosen.
    fileprivate func handleUploadKey(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard selection.rect != nil, !selection.isDragging, !editor.isDragging else { return false }
        let relevant = keyCode == ScreenshotUploadFlow.keyU || uploadFlow.isActive
        guard relevant, let step = uploadFlow.handleKey(keyCode, modifiers: modifiers, targets: targets,
                                                        uncovered: uncoveredSensitiveCount) else { return false }
        showsMoreMenu = false
        runUpload(step)
        refresh()
        return true
    }

    fileprivate func runUpload(_ step: ScreenshotUploadFlow.Step) {
        switch step {
        case .none:
            break
        case let .upload(hostID, redact):
            if redact { sensitiveInfo.perform(.applyAll, crop: selection.rect) }
            finish(.upload(hostID: hostID))
        case .openSettings:
            onEvent?(self, .openImageHostSettings)
        }
    }
}

// MARK: - Sensitive information

extension ScreenshotOverlayView {
    /// The panel edits the same document as the toolbar, so its mosaics undo like any other.
    private func connectSensitiveInfo() {
        sensitiveInfo.annotations = { [weak self] in self?.editor.document.annotations ?? [] }
        sensitiveInfo.addMosaics = { [weak self] rects in self?.editor.addMosaics(over: rects) ?? [] }
        sensitiveInfo.removeAnnotations = { [weak self] ids in self?.editor.removeAnnotations(ids) }
        sensitiveInfo.onChange = { [weak self] in
            guard let self else { return }
            refresh()
            // A background scan can finish while the user is still typing.
            if textView == nil { window?.makeFirstResponder(self) }
        }
    }

    /// Reads the whole display once a region is first chosen, so moving the region later
    /// only changes which findings the panel lists.
    func scanForSensitiveInfo() {
        sensitiveInfo.scan(display.image, scale: display.scale)
    }

    private func layOutSensitiveInfo() {
        let crop = selection.isDragging ? nil : selection.rect
        sensitiveInfo.layout(in: self, crop: crop, hidden: crop == nil) { [bounds] size in
            ScreenshotSensitiveInfoController.panelFrame(beside: crop ?? .zero, size: size, in: bounds)
        }
    }
}

// MARK: - Counter notes

extension ScreenshotOverlayView {
    private func makeCounterNoteControls() -> ScreenshotCounterNoteControls {
        let controls = ScreenshotCounterNoteControls(in: self)
        controls.onChange = { [weak self] in self?.refresh() }
        controls.onEdit = { [weak self] id, fromRow in self?.beginCounterNoteEditing(id, fromRow: fromRow) }
        controls.onAction = { [weak self] action in self?.handleCounterNoteAction(action) }
        counterNotes = controls
        return controls
    }

    private func beginCounterNoteEditing(_ id: UUID, fromRow: Bool = false) {
        guard !selection.isDragging, !editor.isDragging, let crop = selection.rect,
              let frame = editor.document.annotation(id: id)?.frame, crop.intersects(frame) else { return }
        endTextEditing()
        endCounterNoteEditing()
        guard editor.selectCounter(id: id), let counter = editor.selected,
              let number = editor.document.counterNumber(of: id) else { return }
        let controls = counterNotes ?? makeCounterNoteControls()
        controls.open(id: id, label: ScreenshotAnnotation.counterLabel(number, as: counter.style.counterLabel),
                      color: counter.style.color, text: counter.counterNote ?? "", fromRow: fromRow)
        refresh()
        controls.focusEditor()
    }

    private func endCounterNoteEditing(commit: Bool = true, clear: Bool = false) {
        guard let counterNotes, let id = counterNotes.editingID else { return }
        if commit { editor.setCounterNote(clear ? "" : counterNotes.draft ?? "", for: id) }
        counterNotes.close()
        window?.makeFirstResponder(self)
        refresh()
    }

    private func handleCounterNoteAction(_ action: ScreenshotCounterNoteControls.EditAction) {
        switch action {
        case .commit: endCounterNoteEditing()
        case .cancel: endCounterNoteEditing(commit: false)
        case .clear: endCounterNoteEditing(clear: true)
        case .next, .previous:
            guard let id = counterNotes?.editingID, let crop = selection.rect else { return }
            let visible = editor.document.annotations.filter { crop.intersects($0.frame) }
            let target = ScreenshotCounterNote.neighbor(of: id, backward: action == .previous, in: visible)
            endCounterNoteEditing()
            if let target { beginCounterNoteEditing(target) }
        }
    }

    private func layoutCounterNotes(crop: CGRect, toolbarFrame: (CGRect) -> CGRect) -> CGRect {
        let selected = editor.selected.flatMap { $0.tool == .counter && crop.intersects($0.frame) ? $0 : nil }
        let notes = ScreenshotCounterNote.entries(
            in: editor.document.annotations, crop: crop, editingID: counterNotes?.editingID,
            draft: counterNotes?.draft, placeholder: L("screenshot.counterNote.emptyPreview")
        )
        guard counterNotes != nil || selected != nil || !notes.isEmpty else { return crop }
        let controls = counterNotes ?? makeCounterNoteControls()
        if !notes.isEmpty {
            controls.sampleBackground(from: display, crop: crop.offsetBy(dx: display.frame.minX, dy: display.frame.minY))
        }
        return controls.layout(notes: notes, crop: crop,
                               selected: editor.isDragging ? nil : selected, avoidingToolbar: toolbarFrame)
    }
}
