// swiftlint:disable file_length
import AppKit

/// The long image at its size in points, with the annotations over it, inside the editor's scroll
/// view. Everything here is in the image's own points, whatever the zoom: the scroll view scales the
/// whole view. It takes the pointer and the keys and feeds them to `ScreenshotAnnotationEditor`,
/// the same editor the region overlay uses, with the whole image as the region.
@MainActor
final class ScreenshotLongImageCanvas: NSView {
    enum Event: Equatable {
        case finish(ScreenshotOutputAction, [ScreenshotAnnotation])
        case cancelled
        /// Opened from the stitch panel: go back to it.
        case back
        case openImageHostSettings
        /// ⌘+ (positive), ⌘− (negative) or ⌘0 (zero, back to the width).
        case zoom(Int)
    }

    /// Opened images: what the image is and what it allows; a scrolling capture uses the defaults.
    var options = ScreenshotLongImageOptions() {
        didSet { refresh() }
    }
    /// The part of the image kept, in its points; nil keeps it whole.
    private(set) var crop: CGRect?
    /// The box being adjusted while the crop tool is on.
    private(set) var cropDraft: CGRect?
    private(set) var cropAspect: ScreenshotCropAspect = .free
    /// The handle being dragged (nil: a new box), the box and the pointer when the drag began.
    private struct CropDrag {
        var handle: ScreenshotCropGeometry.Handle?
        var start: CGRect
        var origin: CGPoint
    }

    private var cropDrag: CropDrag?
    /// Crops share the undo history with the annotations: each remembers how many annotation steps
    /// came before it.
    private var cropUndo: [(depth: Int, crop: CGRect?)] = []
    private var cropRedo: [(depth: Int, crop: CGRect?)] = []
    private var lastUndoDepth = 0
    private let cropOverlay = ScreenshotCropOverlayView()

    var isCropping: Bool { cropDraft != nil }
    /// Leaving now would drop the edits: the card asks first.
    private(set) var leavePrompt: ScreenshotLeavePrompt?
    /// Something was marked, cropped or beautified.
    var hasEdits: Bool {
        !editor.document.annotations.isEmpty || crop != nil || editor.beautification.isEnabled
    }
    /// What is copied or saved: the crop, or the whole image.
    var keptRect: CGRect { crop ?? bounds }

    let image: CGImage
    /// Pixels per point of the image.
    let scale: CGFloat
    var onOperation: (String) -> Void {
        get { editor.onOperation }
        set { editor.onOperation = newValue }
    }
    private(set) var editor: ScreenshotAnnotationEditor
    private let toolStyles: ScreenshotToolStyleStore
    /// The color button's panel is open.
    private(set) var showsColorPanel = false
    /// The eyedropper is on: the next click takes the color under the pointer.
    private(set) var isPickingColor = false
    private(set) var showsMoreMenu = false
    /// The upload menu and the questions asked before an upload.
    private(set) var uploadFlow = ScreenshotUploadFlow()
    /// The image hosts the upload menu offers; read once per image.
    var uploadTargets: () -> [ScreenshotUploadTarget] = { [] }
    private lazy var targets: [ScreenshotUploadTarget] = uploadTargets()
    private let canvas: ScreenshotAnnotationCanvasView
    let mosaicPreparation = ScreenshotMosaicPreparation()
    let beautificationPanel = ScreenshotBeautificationPanel()
    private let textMeasurer: (any ScreenshotTextHeightMeasuring)?
    /// The field for typing a text annotation, while one is typed.
    private(set) var textView: ScreenshotAnnotationTextView?
    private var textOrigin: CGPoint = .zero
    private(set) var counterNotes: ScreenshotCounterNoteControls?
    var isExportInProgress = false

    /// Finds sensitive text on the whole image and keeps the panel that suggests mosaics.
    let sensitiveInfo: ScreenshotSensitiveInfoController

    var onEvent: ((Event) -> Void)?
    /// Called after every change, so the toolbar and the minimap can follow.
    var onChange: (() -> Void)?

    init(image: CGImage, scale: CGFloat, textMeasurer: (any ScreenshotTextHeightMeasuring)? = nil,
         sensitiveScanner: (any ScreenshotSensitiveInfoScanning)? = nil,
         toolStyles: ScreenshotToolStyleStore = ScreenshotToolStyleStore()) {
        self.image = image
        self.toolStyles = toolStyles
        editor = ScreenshotAnnotationEditor(toolStyles: toolStyles.styles)
        self.scale = max(scale, 1)
        self.textMeasurer = textMeasurer
        sensitiveInfo = ScreenshotSensitiveInfoController(scanner: sensitiveScanner)
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / self.scale,
                            height: CGFloat(image.height) / self.scale)
        canvas = ScreenshotAnnotationCanvasView(frame: bounds, source: image)
        super.init(frame: bounds)
        wantsLayer = true
        canvas.autoresizingMask = [.width, .height]
        addSubview(canvas)
        cropOverlay.frame = bounds
        cropOverlay.autoresizingMask = [.width, .height]
        addSubview(cropOverlay)
        editor.preparesMosaicGeometry = textMeasurer != nil
        mosaicPreparation.onChange = { [weak self] in self?.refresh() }
        connectSensitiveInfo()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func releaseImage() {
        counterNotes?.close()
        beautificationPanel.dismiss()
        mosaicPreparation.retire()
        editor.cancelGeometry()
        sensitiveInfo.cancel()
        canvas.releaseImage()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawImage(in: dirtyRect, context: context)
    }

    /// The part of the image under `rect`, so a tall image is never drawn whole for one tile.
    func drawImage(in rect: CGRect, context: CGContext) {
        guard let pixels = ScreenCaptureGeometry.pixelRect(
            for: rect, displayFrame: bounds, imageSize: ScreenPixelSize(width: image.width, height: image.height)
        ), let piece = image.cropping(to: pixels) else { return }
        context.interpolationQuality = .high
        ScreenshotRenderer.drawImage(piece, in: CGRect(x: pixels.minX / scale, y: pixels.minY / scale,
                                                       width: pixels.width / scale, height: pixels.height / scale),
                                     context: context)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        mouseDown(at: location(of: event), clickCount: event.clickCount, shift: event.modifierFlags.contains(.shift))
    }

    override func mouseDragged(with event: NSEvent) {
        mouseDragged(to: location(of: event), shift: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) {
        mouseUp(at: location(of: event), shift: event.modifierFlags.contains(.shift))
    }

    func mouseDown(at point: CGPoint, clickCount: Int, shift: Bool = false) {
        endTextEditing()
        endCounterNoteEditing()
        window?.makeFirstResponder(self)
        if let draft = cropDraft {
            let zoom = max(enclosingScrollView?.magnification ?? 1, 0.05)
            let handle = ScreenshotCropGeometry.hit(point, in: draft, reach: ScreenshotCropGeometry.handleReach / zoom)
            cropDrag = CropDrag(handle: handle, start: draft, origin: point)
            return
        }
        if isPickingColor {
            pickColor(at: point)
            return
        }
        if clickCount >= 2, counterNotes != nil, keptRect.contains(point),
           let counter = editor.document.hit(at: point), counter.tool == .counter {
            beginCounterNoteEditing(counter.id)
            return
        }
        let hit: ScreenshotSelection.Hit = bounds.contains(point) ? .inside : .outside
        switch editor.mouseDown(at: point, clickCount: clickCount, shift: shift, crop: bounds, cropHit: hit) {
        case let .beginText(origin):
            beginTextEditing(at: origin, text: "", fontSize: editor.style.fontSize,
                             style: editor.style)
        case let .editText(id):
            if let annotation = editor.document.annotation(id: id), let editable = annotation.editableText {
                beginTextEditing(at: editable.origin, text: editable.text, fontSize: editable.fontSize,
                                 style: annotation.style)
            }
        case .handled, .ignored:
            break
        }
        refresh()
    }

    func mouseDragged(to point: CGPoint, shift: Bool = false) {
        if let drag = cropDrag {
            let ratio = cropAspect.ratio(for: bounds.size)
            if let handle = drag.handle {
                cropDraft = ScreenshotCropGeometry.drag(handle, from: drag.start,
                                                        by: CGSize(width: point.x - drag.origin.x,
                                                                   height: point.y - drag.origin.y),
                                                        in: bounds, ratio: ratio)
            } else {
                cropDraft = ScreenshotCropGeometry.box(from: drag.origin, to: point, in: bounds, ratio: ratio)
            }
            autoscroll(to: point)
            refresh()
            return
        }
        guard editor.isDragging else { return }
        editor.mouseDragged(to: point, shift: shift)
        // Drawing past the visible part scrolls the image along.
        autoscroll(to: point)
        refresh()
    }

    func mouseUp(at point: CGPoint, shift: Bool = false) {
        if let drag = cropDrag {
            cropDrag = nil
            // A click outside the box, or a box too small to keep, leaves the box as it was.
            if let draft = cropDraft, draft.width < ScreenshotCropGeometry.minimumSide
                || draft.height < ScreenshotCropGeometry.minimumSide {
                cropDraft = drag.start
            }
            refresh()
            return
        }
        guard editor.isDragging else { return }
        editor.mouseUp(at: point, shift: shift)
        // A callout was just drawn: type its text in its box.
        if textView == nil, let callout = editor.calloutDraft, let editable = callout.editableText {
            beginTextEditing(at: editable.origin, text: "", fontSize: editable.fontSize,
                             style: callout.style)
        }
        refresh()
    }

    private func autoscroll(to point: CGPoint) {
        guard enclosingScrollView != nil, !visibleRect.contains(point) else { return }
        scrollToVisible(CGRect(origin: point, size: .zero).insetBy(dx: -8, dy: -8))
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if !handleKeyDown(event.keyCode, modifiers: event.modifierFlags,
                          characters: event.charactersIgnoringModifiers, isRepeat: event.isARepeat) {
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !isExportInProgress else { return false }
        // While typing, ⌘C, ⌘A, ⌘Z and the like belong to the text field.
        if let textView { return textView.commitIfRequested(event) }
        if let counterNotes, counterNotes.editingID != nil {
            guard event.type == .keyDown, !counterNotes.hasMarkedText,
                  event.keyCode == ScreenshotOverlayView.Key.keyS else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if modifiers == [.command, .option], options.canReplaceOriginal {
                finish(.replaceOriginal)
            } else if modifiers == .command {
                finish(.save)
            } else {
                return false
            }
            return true
        }
        guard event.type == .keyDown,
              event.modifierFlags.contains(.command) || ScreenshotAnnotationClipboardCommand(
                  keyCode: event.keyCode, modifiers: event.modifierFlags) != nil else { return false }
        return handleKeyDown(event.keyCode, modifiers: event.modifierFlags,
                             characters: event.charactersIgnoringModifiers, isRepeat: event.isARepeat)
    }

    /// - Returns: whether the key meant something here.
    @discardableResult
    func handleKeyDown(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                       characters: String? = nil, isRepeat: Bool = false) -> Bool {
        typealias Key = ScreenshotOverlayView.Key
        guard !isExportInProgress, textView == nil, counterNotes?.editingID == nil else { return false }
        let command = modifiers.contains(.command)
        if isCropping { return handleCropKey(keyCode, modifiers: modifiers, characters: characters) }
        if let clipboard = ScreenshotAnnotationClipboardCommand(keyCode: keyCode, modifiers: modifiers) {
            if editor.handleClipboard(clipboard, in: visibleRect, isRepeat: isRepeat) {
                refresh()
            } else if clipboard == .copy, command {
                finish(.copy)
            }
            return true
        }
        let plainKey = modifiers.intersection([.command, .option, .control, .shift]).isEmpty
        if command, let zoom = Self.zoomStep(keyCode: keyCode, characters: characters) {
            onEvent?(.zoom(zoom))
            return true
        }
        if handleUploadKey(keyCode, modifiers: modifiers) { return true }
        switch keyCode {
        case Key.tab where plainKey && counterNotes != nil && editor.selected?.tool == .counter:
            if let selected = editor.selected { beginCounterNoteEditing(selected.id) }
            return true
        case Key.escape where isPickingColor:
            isPickingColor = false
        case Key.escape where leavePrompt != nil:
            leavePrompt = nil
        case Key.escape where options.showsBack:
            leave(.back)
        case Key.escape:
            leave(.cancelled)
        case Self.keyW where command && options.showsBack:
            onEvent?(.cancelled)
        case Key.keyS where command && modifiers.contains(.option) && options.canReplaceOriginal:
            finish(.replaceOriginal)
        case Self.keyJ where command && options.canAddToStitch:
            finish(.addToStitch)
        case Key.keyX where plainKey && options.allowsCrop:
            startCrop()
        case Key.returnKey where modifiers.contains(.option), Key.enter where modifiers.contains(.option):
            finish(.copyAndSave)
        case Key.returnKey where plainKey, Key.enter where plainKey:
            finish(.copy)
        case Key.keyS where command:
            finish(.save)
        case Key.space where !editor.isDragging && plainKey:
            if !isRepeat { finish(.save) }
        case Key.keyZ where command:
            if modifiers.contains(.shift) { redo() } else { undo() }
        case Key.delete, Key.forwardDelete:
            guard !command else { return false }
            editor.deleteSelected()
        default:
            if plainKey, let tool = ScreenshotAnnotationTool(keyCode: keyCode) {
                editor.selectTool(tool)
            } else if plainKey, editor.handleStyleKey(keyCode) {
                // A preset color or a size step.
            } else if !command, editor.selected != nil,
                      let offset = ScreenshotOverlayView.nudgeOffset(for: keyCode, modifiers: modifiers) {
                editor.nudgeSelected(by: offset)
            } else {
                return false
            }
        }
        refresh()
        return true
    }

    /// ⌘= / ⌘+ zoom in, ⌘− out, ⌘0 back to the width.
    static func zoomStep(keyCode: UInt16, characters: String?) -> Int? {
        switch characters {
        case "=", "+": return 1
        case "-", "_": return -1
        case "0": return 0
        default: break
        }
        switch keyCode {
        case 24, 69: return 1
        case 27, 78: return -1
        case 29, 82: return 0
        default: return nil
        }
    }

    func perform(_ action: ScreenshotEditorToolbarModel.Action) {
        guard !isExportInProgress else { return }
        if !action.keepsTextEditing { endTextEditing() }
        endCounterNoteEditing()
        switch action {
        case .beautify:
            presentBeautification()
            return
        case .toggleColorPanel:
            showsColorPanel.toggle()
            isPickingColor = false
        case .pickColor: isPickingColor.toggle()
        case .cancel: if options.showsBack { onEvent?(.cancelled) } else { leave(.cancelled) }
        case .back: leave(.back)
        case .dismissLeavePrompt: leavePrompt = nil
        case .confirmLeave:
            let prompt = leavePrompt
            leavePrompt = nil
            if let prompt { onEvent?(prompt == .back ? .back : .cancelled) }
        case .undo: undo()
        case .redo: redo()
        case .crop: if isCropping { cancelCrop() } else { startCrop() }
        case let .cropAspect(aspect): setCropAspect(aspect)
        case .applyCrop: applyCrop()
        case .resetCrop: resetCrop()
        case .replaceOriginal:
            finish(.replaceOriginal)
            return
        case .addToStitch: finish(.addToStitch)
        case .save: finish(.save)
        case .copy: finish(.copy)
        case .copyAndSave: finish(.copyAndSave)
        case let .followUp(followUp): finish(.followUp(followUp))
        // A long image is not pinned and its toolbar stays put under it.
        case .scrollCapture, .pin, .dragToolbar, .toggleToolbarPlacement: break
        case .toggleMoreMenu:
            showsMoreMenu.toggle()
            showsColorPanel = false
            uploadFlow.dismiss()
        case .upload, .toggleUploadMenu, .confirmUpload, .dismissUploadPrompt, .openImageHostSettings:
            performUpload(action)
        case .toggleSensitivePanel:
            sensitiveInfo.setPanelShown(!sensitiveInfo.isPanelShown)
            showsMoreMenu = false
        default:
            editor.apply(action)
            // A swatch is the choice: the panel closes, as a menu would.
            if case .color = action { showsColorPanel = false }
            if case .resetStyles = action { showsMoreMenu = false }
        }
        if let textView, let style = editor.shownStyle, let size = editor.shownSize {
            textView.apply(style: style, fontSize: size)
        }
        if !isExportInProgress { window?.makeFirstResponder(textView ?? self) }
        refresh()
    }

    private func finish(_ action: ScreenshotOutputAction) {
        endTextEditing()
        endCounterNoteEditing()
        guard !editor.isDragging, cropDrag == nil else { return }
        // Finishing while cropping keeps the box being adjusted.
        if isCropping { applyCrop() }
        if action == .replaceOriginal {
            showsMoreMenu = false
            refresh()
        }
        mosaicPreparation.cancel(); editor.cancelGeometry()
        onEvent?(.finish(action, editor.document.annotations))
    }

    private func presentBeautification() {
        guard !editor.isDragging, let window else { return }
        let display = ScreenSnapshot.Display(id: 0, frame: bounds, scale: scale, image: image)
        mosaicPreparation.cancel()
        editor.cancelGeometry()
        do {
            let annotations = editor.document.annotations
            let base = try ScreenshotRenderer.render(display, crop: keptRect, annotations: annotations)
            let image = try ScreenshotCounterNoteLayout.append(
                to: base, source: display, crop: keptRect,
                notes: ScreenshotCounterNote.entries(in: annotations, crop: keptRect)
            )
            beautificationPanel.present(source: image, scale: scale, settings: editor.beautification,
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
        let width = editor.selected?.textWrapWidth ?? max(fontSize, bounds.maxX - origin.x)
        let input = ScreenshotAnnotationTextView(text: text, at: origin, width: width, style: style, fontSize: fontSize)
        input.onCommit = { [weak self] in self?.endTextEditing() }
        input.onCancel = { [weak self] in self?.cancelTextEditing() }
        textOrigin = origin
        textView = input
        addSubview(input)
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

    func cancelTextEditing() {
        guard let field = textView else { return }
        textView = nil
        field.removeFromSuperview()
        editor.cancelText()
        window?.makeFirstResponder(self)
        refresh()
    }

    // MARK: Counter notes for opened files

    func installCounterNotes(in view: NSView, onPreviewChange: @escaping () -> Void) {
        let controls = ScreenshotCounterNoteControls(in: view)
        controls.onChange = onPreviewChange
        controls.onEdit = { [weak self] id, fromRow in self?.beginCounterNoteEditing(id, fromRow: fromRow) }
        controls.onAction = { [weak self] action in self?.handleCounterNoteAction(action) }
        counterNotes = controls
    }

    private func beginCounterNoteEditing(_ id: UUID, fromRow: Bool = false) {
        guard let counterNotes, !isCropping, !editor.isDragging,
              let frame = editor.document.annotation(id: id)?.frame, keptRect.intersects(frame) else { return }
        endTextEditing()
        endCounterNoteEditing()
        guard editor.selectCounter(id: id), let counter = editor.selected,
              let number = editor.document.counterNumber(of: id) else { return }
        counterNotes.open(id: id, label: ScreenshotAnnotation.counterLabel(number, as: counter.style.counterLabel),
                          color: counter.style.color, text: counter.counterNote ?? "", fromRow: fromRow)
        refresh()
        counterNotes.focusEditor()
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
            guard let id = counterNotes?.editingID else { return }
            let visible = editor.document.annotations.filter { keptRect.intersects($0.frame) }
            let target = ScreenshotCounterNote.neighbor(of: id, backward: action == .previous, in: visible)
            endCounterNoteEditing()
            if let target {
                if let frame = editor.document.annotation(id: target)?.frame { scrollToVisible(frame) }
                beginCounterNoteEditing(target)
            }
        }
    }

    // MARK: Sensitive information

    /// Suggested mosaics go into the same document, in the image's points, so they undo like any other.
    private func connectSensitiveInfo() {
        sensitiveInfo.annotations = { [weak self] in self?.editor.document.annotations ?? [] }
        sensitiveInfo.addMosaics = { [weak self] rects in self?.editor.addMosaics(over: rects) ?? [] }
        sensitiveInfo.removeAnnotations = { [weak self] ids in self?.editor.removeAnnotations(ids) }
        sensitiveInfo.onChange = { [weak self] in
            guard let self else { return }
            refresh()
            if textView == nil { window?.makeFirstResponder(self) }
        }
    }

    /// Reads the whole long image, band by band, in the background.
    func scanForSensitiveInfo() {
        sensitiveInfo.scan(image, scale: scale)
    }

    // MARK: Mosaic

    private func prepareMosaicGeometry() {
        guard let textMeasurer else { return }
        let crop: CGRect? = bounds
        let image = image, bounds = self.bounds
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

    // MARK: State

    func refresh() {
        // A new mark after an undone crop starts a new history: that crop cannot come back.
        if editor.document.undoDepth > lastUndoDepth, !editor.document.canRedo { cropRedo.removeAll() }
        lastUndoDepth = editor.document.undoDepth
        cropOverlay.model = ScreenshotCropOverlayView.Model(draft: cropDraft, applied: crop, scale: scale)
        prepareMosaicGeometry()
        let selected = editor.editingTextID == nil ? editor.selected : nil
        canvas.model = ScreenshotAnnotationCanvasView.Model(crop: bounds, annotations: editor.visibleAnnotations,
                                                            selection: selected?.frame,
                                                            handles: editor.selectionHandles,
                                                            bendHandle: editor.bendHandle)
        if toolStyles.styles != editor.toolStyles { toolStyles.styles = editor.toolStyles }
        window?.invalidateCursorRects(for: self)
        onChange?()
    }

    /// The eyedropper's click: the color of the image under the pointer becomes the color.
    private func pickColor(at point: CGPoint) {
        isPickingColor = false
        showsColorPanel = false
        let pixel = ScreenshotMagnifier.pixel(at: point, displaySize: bounds.size,
                                              imageSize: ScreenPixelSize(width: image.width, height: image.height))
        if let rgb = ScreenshotMagnifier.color(of: image, at: pixel) {
            editor.setColor(ScreenshotAnnotationStyle.Color(rgb))
        }
        refresh()
    }

    override func resetCursorRects() {
        if isPickingColor { addCursorRect(visibleRect, cursor: .crosshair) }
    }

    private func location(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }
}

// MARK: - Upload

extension ScreenshotLongImageCanvas {
    /// The toolbar for the editor's current state; there is no scrolling capture from a long image.
    var toolbarState: ScreenshotEditorToolbarModel.State {
        var state = ScreenshotEditorToolbarModel.State(editor: editor, showsColorPanel: showsColorPanel,
                                                       isPickingColor: isPickingColor, showsScrollCapture: false,
                                                       showsPin: false, showsMoreMenu: showsMoreMenu,
                                                       canShowSensitivePanel: sensitiveInfo.hasFindings,
                                                       showsSensitivePanel: sensitiveInfo.isPanelShown,
                                                       mosaicPreparation: mosaicPreparation.state)
        state.uploadTargets = targets
        state.showsUploadMenu = uploadFlow.showsMenu
        state.uploadPrompt = uploadFlow.prompt
        state.canUndo = editor.document.canUndo || !cropUndo.isEmpty
        state.canRedo = editor.document.canRedo || !cropRedo.isEmpty
        state.showsCrop = options.allowsCrop
        state.isCropping = isCropping
        state.cropAspect = cropAspect
        state.showsBack = options.showsBack
        state.savesCopy = options.savesCopy
        state.canReplaceOriginal = options.canReplaceOriginal
        state.canAddToStitch = options.canAddToStitch
        state.leavePrompt = leavePrompt
        return state
    }

    /// U uploads, ⇧U opens the host menu; while the menu or the sensitive-info prompt is shown, it takes the keys.
    /// - Returns: whether the key belonged to the upload.
    func handleUploadKey(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard keyCode == ScreenshotUploadFlow.keyU || uploadFlow.isActive, !editor.isDragging,
              let step = uploadFlow.handleKey(keyCode, modifiers: modifiers, targets: targets,
                                              uncovered: sensitiveInfo.uncoveredCount(in: nil)) else { return false }
        showsMoreMenu = false
        runUpload(step)
        refresh()
        return true
    }

    /// The toolbar's upload button, its host menu and the sensitive-info prompt.
    func performUpload(_ action: ScreenshotEditorToolbarModel.Action) {
        switch action {
        case let .upload(hostID):
            showsMoreMenu = false
            runUpload(uploadFlow.request(hostID, targets: targets, uncovered: sensitiveInfo.uncoveredCount(in: nil)))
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
        default: break
        }
    }

    private func runUpload(_ step: ScreenshotUploadFlow.Step) {
        switch step {
        case .none: break
        case let .upload(hostID, redact):
            if redact { sensitiveInfo.perform(.applyAll, crop: nil) }
            finish(.upload(hostID: hostID))
        case .openSettings:
            onEvent?(.openImageHostSettings)
        }
    }
}

// MARK: - Crop

extension ScreenshotLongImageCanvas {
    static let keyW: UInt16 = 13
    static let keyJ: UInt16 = 38

    func startCrop() {
        guard options.allowsCrop, !isCropping, !editor.isDragging else { return }
        endTextEditing()
        showsMoreMenu = false
        showsColorPanel = false
        cropDraft = ScreenshotCropGeometry.centered(ratio: cropAspect.ratio(for: bounds.size), in: bounds,
                                                    around: keptRect)
        refresh()
    }

    /// Keeps the box: it becomes the crop, one step in the undo history.
    func applyCrop() {
        guard let draft = cropDraft else { return }
        cropDraft = nil
        cropDrag = nil
        let snapped = ScreenshotCropGeometry.snapped(draft, scale: scale, in: bounds)
        let next: CGRect? = snapped.size == bounds.size ? nil : snapped
        if next != crop {
            cropUndo.append((editor.document.undoDepth, crop))
            cropRedo.removeAll()
            crop = next
            onOperation("screenshot.edit.crop")
        }
        refresh()
    }

    /// Back to the stitch panel (`.back`) or closed (`.cancelled`); an opened image with edits asks first.
    /// Asked once: leaving again while the card shows goes ahead.
    func leave(_ event: Event) {
        guard hasEdits, leavePrompt == nil, event == .back || options.allowsCrop else {
            leavePrompt = nil
            onEvent?(event)
            return
        }
        endTextEditing()
        showsMoreMenu = false
        leavePrompt = event == .back ? .back : .close(savesCopy: options.savesCopy)
        refresh()
    }

    func cancelCrop() {
        guard isCropping else { return }
        cropDraft = nil
        cropDrag = nil
        refresh()
    }

    /// The box covers the whole image again; applying it removes the crop.
    func resetCrop() {
        guard isCropping else { return }
        cropAspect = .free
        cropDraft = bounds
        refresh()
    }

    func setCropAspect(_ aspect: ScreenshotCropAspect) {
        cropAspect = aspect
        if let draft = cropDraft {
            cropDraft = ScreenshotCropGeometry.centered(ratio: aspect.ratio(for: bounds.size), in: bounds,
                                                        around: draft)
        }
        refresh()
    }

    func undo() {
        if let last = cropUndo.last, last.depth == editor.document.undoDepth {
            cropUndo.removeLast()
            cropRedo.append((editor.document.undoDepth, crop))
            crop = last.crop
            onOperation("screenshot.edit.undo")
        } else {
            editor.undo()
        }
        lastUndoDepth = editor.document.undoDepth
        refresh()
    }

    func redo() {
        if let last = cropRedo.last, last.depth == editor.document.undoDepth {
            cropRedo.removeLast()
            cropUndo.append((editor.document.undoDepth, crop))
            crop = last.crop
            onOperation("screenshot.edit.redo")
        } else {
            editor.redo()
        }
        lastUndoDepth = editor.document.undoDepth
        refresh()
    }

    /// While cropping, keys adjust or end the crop and nothing else; zooming still works.
    func handleCropKey(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) -> Bool {
        typealias Key = ScreenshotOverlayView.Key
        let command = modifiers.contains(.command)
        if command, let zoom = Self.zoomStep(keyCode: keyCode, characters: characters) {
            onEvent?(.zoom(zoom))
            return true
        }
        switch keyCode {
        case Key.escape, Key.keyX where !command: cancelCrop()
        case Key.returnKey, Key.enter: applyCrop()
        default: return command ? false : true
        }
        return true
    }
}
