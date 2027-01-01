// swiftlint:disable file_length
import AppKit
import Combine

/// Connects the shared editor to the stitch document and its single history.
@MainActor
final class ScreenshotStitchAnnotationSession: ObservableObject {
    typealias Toolbar = ScreenshotEditorToolbarModel
    typealias Key = ScreenshotOverlayView.Key

    @Published private(set) var isAnnotating = false
    @Published private(set) var asksToClose = false
    @Published private(set) var isCropping = false
    @Published private(set) var cropAspect = ScreenshotCropAspect.free
    @Published private(set) var cropDraft: CGRect?
    @Published private(set) var isTyping = false
    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var notice: String?
    private(set) var editor: ScreenshotAnnotationEditor
    private var lastTool: ScreenshotAnnotationTool = .rect
    private var selectedOwner: UUID?
    private var baseline: [ScreenshotAnnotation] = []
    private var styleKey: String?
    private var keyNudge = false
    private var geometry: ScreenshotStitchAnnotationGeometry?
    private let preparation = ScreenshotMosaicPreparation()
    private let styles: ScreenshotToolStyleStore
    private let measurer: (any ScreenshotTextHeightMeasuring)?
    private struct CropDrag {
        let start: CGPoint
        let rect: CGRect
        let handle: ScreenshotCropGeometry.Handle?
    }
    private var cropDrag: CropDrag?
    private var pendingFocus: CGPoint?
    private var scanImage: CGImage?
    private let sensitiveScanner: (any ScreenshotSensitiveInfoScanning)?
    private(set) var sensitiveInfo: ScreenshotSensitiveInfoController?
    private var uploadFlow = ScreenshotUploadFlow()
    var uploadTargets: () -> [ScreenshotUploadTarget] = { [] }
    weak var surface: ScreenshotStitchEditingSurface?
    weak var viewport: ScreenshotStitchEditingScrollView?
    weak var model: ScreenshotStitchModel?
    var onDeliver: ((ScreenshotOutputAction) -> Void)?
    var onClose: (() -> Void)?
    var onDiscard: (() -> Void)?
    var onOpenImageHostSettings: (() -> Void)?
    var isSpaceHeld = false

    init(model: ScreenshotStitchModel, styles: ScreenshotToolStyleStore,
         measurer: (any ScreenshotTextHeightMeasuring)?, scanner: (any ScreenshotSensitiveInfoScanning)?) {
        self.model = model
        self.styles = styles
        self.measurer = measurer
        sensitiveScanner = scanner
        editor = ScreenshotAnnotationEditor(toolStyles: styles.styles)
        editor.preparesMosaicGeometry = measurer != nil
        preparation.onChange = { [weak self] in self?.changed() }
    }

    var state: Toolbar.State {
        var state = Toolbar.State(editor: editor, showsColorPanel: false, isPickingColor: isPickingColor,
                                  showsScrollCapture: false,
                                  canShowSensitivePanel: sensitiveInfo?.hasFindings == true,
                                  showsSensitivePanel: sensitiveInfo?.isPanelShown == true,
                                  mosaicPreparation: preparation.state)
        if let request = editor.geometryRequest { state.mosaicScope = request.scope }
        state.showsCrop = true
        state.isCropping = isCropping
        state.cropAspect = cropAspect
        state.uploadTargets = uploadTargets()
        state.showsUploadMenu = uploadFlow.showsMenu
        state.uploadPrompt = uploadFlow.prompt
        return state
    }

    private(set) var isPickingColor = false

    func setAnnotating(_ enabled: Bool) {
        guard enabled != isAnnotating, model?.isEmpty == false else { return }
        if isCropping { cancelCrop() }
        surface?.finishCounterNote()
        surface?.finishText()
        model?.commitCanvasDraft()
        model?.endCoalescingChanges()
        isPickingColor = false
        isAnnotating = enabled
        if enabled {
            editor.replaceToolStyles(styles.styles)
            editor.selectTool(lastTool)
            model?.selection = nil
        } else {
            if let tool = editor.tool { lastTool = tool; editor.selectTool(tool) }
            editor.deselect()
        }
        synchronize()
        changed()
    }

    func selectTool(_ tool: ScreenshotAnnotationTool) {
        if isCropping { cancelCrop() }
        surface?.finishCounterNote()
        surface?.finishText()
        if isAnnotating, editor.tool == tool {
            setAnnotating(false)
            return
        }
        lastTool = tool
        if !isAnnotating { setAnnotating(true) } else { editor.selectTool(tool) }
        synchronize()
        changed()
    }

    /// A double click in stitch mode resolves the visible fragment before the mode changes.
    func activateMark(at point: CGPoint) {
        guard let hit = hit(at: point, includesInterior: true) else { return }
        lastTool = hit.projection.annotation.tool
        pendingFocus = point
        setAnnotating(true)
        synchronize(selection: hit.id, owner: hit.projection.owner)
        changed()
    }

    func synchronize(selection: UUID? = nil, owner: UUID? = nil) {
        guard let preview = model?.preview, !editor.isDragging, !isTyping, styleKey == nil else { return }
        geometry = preview.annotationGeometry
        let selected = selection ?? editor.selectedID
        selectedOwner = selection == nil ? selectedOwner : owner
        let representatives = model?.marks.compactMap { mark -> ScreenshotAnnotation? in
            let projections = mark.project(in: preview.annotationGeometry)
            let chosen = (selected == mark.id ? projections.first { $0.owner == selectedOwner } : nil)
                ?? projections.first
            if selected == mark.id { selectedOwner = chosen?.owner }
            return chosen?.annotation.identified(as: mark.id)
        } ?? []
        if representatives != editor.document.annotations || selected != editor.selectedID {
            editor.replaceAnnotations(representatives, selecting: selected)
        }
        baseline = representatives
    }

    private func hit(at point: CGPoint, includesInterior: Bool = false) -> (id: UUID, projection: ScreenshotStitchMark.Projection)? {
        guard let geometry, geometry.bounds.contains(point), let model else { return nil }
        for mark in model.marks.reversed() {
            if let projected = mark.project(in: geometry).last(where: { $0.contains(point, includesInterior: includesInterior) }) {
                return (mark.id, projected)
            }
        }
        return nil
    }

    func press(at point: CGPoint, clickCount: Int, shift: Bool, reach: CGFloat) -> ScreenshotAnnotationEditor.Press {
        guard let model, !model.isRenderingAnnotationGeometry else { return .ignored }
        synchronize()
        guard let geometry else { return .ignored }
        notice = nil
        model.endCoalescingChanges()
        if isCropping {
            guard let cropDraft else { return .ignored }
            cropDrag = CropDrag(start: point, rect: cropDraft,
                                handle: ScreenshotCropGeometry.hit(point, in: cropDraft, reach: reach))
            return .handled
        }
        if isPickingColor, let image = model.preview?.image {
            let pixel = ScreenshotMagnifier.pixel(at: point, displaySize: geometry.bounds.size,
                                                   imageSize: ScreenPixelSize(width: image.width, height: image.height))
            if let rgb = ScreenshotMagnifier.color(of: image, at: pixel) {
                editor.setColor(ScreenshotAnnotationStyle.Color(rgb))
                commit()
            }
            isPickingColor = false
            changed()
            return .handled
        }
        let wantsHandle = (editor.selectionHandles + [editor.bendHandle].compactMap { $0 })
            .contains { hypot($0.x - point.x, $0.y - point.y) <= reach }
        let match = hit(at: point)
        if !wantsHandle, let match {
            synchronize(selection: match.id, owner: match.projection.owner)
        }
        let result = editor.mouseDown(at: point, clickCount: clickCount, shift: shift, crop: geometry.bounds,
                                      cropHit: geometry.bounds.contains(point) ? .inside : .outside,
                                      handleReach: reach, allowsAnnotationHit: match != nil, hitID: match?.id)
        changed()
        return result
    }

    func drag(to point: CGPoint, shift: Bool) {
        if let drag = cropDrag, let bounds = geometry?.bounds {
            let ratio = cropAspect.ratio(for: bounds.size)
            cropDraft = drag.handle.map {
                ScreenshotCropGeometry.drag($0, from: drag.rect,
                    by: CGSize(width: point.x - drag.start.x, height: point.y - drag.start.y), in: bounds, ratio: ratio)
            } ?? ScreenshotCropGeometry.box(from: drag.start, to: point, in: bounds, ratio: ratio)
        } else {
            editor.mouseDragged(to: point, shift: shift)
        }
        changed()
    }

    func release(at point: CGPoint, shift: Bool) {
        if let drag = cropDrag {
            cropDrag = nil
            if let cropDraft, min(cropDraft.width, cropDraft.height) < ScreenshotCropGeometry.minimumSide {
                self.cropDraft = drag.rect
            }
        } else if editor.isDragging {
            editor.mouseUp(at: point, shift: shift)
            commit()
        }
        changed()
    }

    func setCounterNote(_ text: String, for id: UUID) {
        guard let model, let index = model.marks.firstIndex(where: { $0.id == id }),
              model.marks[index].fragments.first?.annotation.tool == .counter else { return }
        let note = ScreenshotCounterNote.normalized(text)
        guard model.marks[index].fragments[0].annotation.counterNote != note else { return }
        // Edit the stored counter so a draft can still commit after its image is trimmed or moved.
        var marks = model.marks
        marks[index].fragments[0].annotation.counterNote = note
        model.endCoalescingChanges()
        model.replaceMarks(marks, label: "screenshot.tool.counter")
        synchronize()
        changed()
    }

    func selectCounter(_ id: UUID) {
        synchronize(selection: id)
        changed()
    }

    func typing(_ enabled: Bool) { isTyping = enabled }

    func finishText(_ text: String, at origin: CGPoint, width: CGFloat) {
        editor.commitText(text, at: origin, wrapWidth: width)
        isTyping = false
        commit()
        changed()
    }

    func cancelText() {
        editor.cancelText()
        isTyping = false
        changed()
    }

    private func revisedMarks() -> [ScreenshotStitchMark] {
        guard let geometry, let model else { return [] }
        let previous = Dictionary(uniqueKeysWithValues: baseline.map { ($0.id, $0) })
        let updated = Dictionary(uniqueKeysWithValues: editor.document.annotations.map { ($0.id, $0) })
        var marks = model.marks.compactMap { original -> ScreenshotStitchMark? in
            guard let before = previous[original.id] else { return original }
            guard let after = updated[original.id] else { return nil }
            guard before != after else { return original }
            var mark = original
            let owner = (editor.selectedID == original.id ? selectedOwner : nil)
                ?? original.project(in: geometry).first?.owner
            mark.edit(from: before, to: after, owner: owner, in: geometry)
            return mark
        }
        for annotation in editor.document.annotations where previous[annotation.id] == nil {
            let mark = ScreenshotStitchMark(annotation, in: geometry)
            if !mark.fragments.isEmpty { marks.append(mark) }
        }
        return marks
    }

    private func commit(key: String? = nil, label: ScreenshotAnnotationTool? = nil, recordingUndo: Bool = true) {
        guard let model, editor.document.annotations != baseline else { return }
        let label = label ?? editor.selected?.tool ?? editor.optionsTool ?? baseline.last?.tool
        model.replaceMarks(revisedMarks(), label: label.map { "screenshot.tool.\($0.rawValue)" }
                           ?? "screenshot.stitch.annotate", key: key, recordingUndo: recordingUndo)
        baseline = editor.document.annotations
        if let id = editor.selectedID, let mark = model.marks.first(where: { $0.id == id }) {
            if !mark.fragments.contains(where: { $0.owner == selectedOwner }) { selectedOwner = mark.fragments.first?.owner }
        } else {
            editor.deselect()
            editor.cancelGeometry()
        }
        prepareMosaic()
        if editor.geometryRequest == nil { synchronize() }
    }

    private func prepareMosaic() {
        guard let measurer, let preview = model?.preview else { return }
        let bounds = preview.annotationGeometry.bounds
        let pixels = CGRect(x: 0, y: 0, width: preview.image.width, height: preview.image.height)
        let scaleX = pixels.width / bounds.width, scaleY = pixels.height / bounds.height
        let toPixels = CGAffineTransform(scaleX: scaleX, y: scaleY)
        preparation.update(editor: editor, region: bounds, prepare: { mosaic in
            let annotation = ScreenshotAnnotation(kind: .mosaic(mosaic)).mapped(by: toPixels)
            guard let scaled = annotation.mosaic else { throw CancellationError() }
            let found = try await ScreenshotMosaicPreparation.prepare(scaled, crop: pixels, image: preview.image,
                                                                       bounds: pixels, measurer: measurer)
            return ScreenshotTextGeometry(lines: found.lines.map { $0.applying(toPixels.inverted()) },
                                          height: found.height.map { $0 / scaleY })
        }, commit: { [weak self] id, geometry in
            guard let self, self.model?.preview?.image === preview.image else { return }
            self.editor.completeGeometry(id, geometry: geometry)
            self.commit(recordingUndo: false)
            self.changed()
        })
    }

    func canvasModel(for preview: ScreenshotStitchModel.Preview, interactive: Bool = false,
                     magnification: CGFloat = 1) -> ScreenshotAnnotationCanvasView.Model {
        let geometry = preview.annotationGeometry
        let visible = (interactive && editor.isDragging ? revisedMarks() : model?.marks ?? [])
            .flatMap { $0.project(in: geometry) }
        let editingID = editor.editingTextID
        var annotations = visible.compactMap { projection -> ScreenshotAnnotation? in
            let mark = projection.annotation
            guard interactive, mark.id == editingID else { return mark }
            return editor.visibleAnnotations.first { $0.id == editingID }
        }
        let draftClips: [UUID: CGRect]
        if interactive, let draft = editor.draft, draft.isMosaic {
            let fragments = ScreenshotStitchMark(draft, in: geometry).project(in: geometry)
            annotations.append(contentsOf: fragments.map(\.annotation))
            draftClips = Self.clips(fragments)
        } else {
            if interactive { annotations += [editor.draft, editor.calloutDraft].compactMap { $0 } }
            draftClips = [:]
        }
        let clips = Self.clips(visible).merging(draftClips) { first, _ in first }
        return ScreenshotAnnotationCanvasView.Model(
            crop: geometry.bounds, annotations: annotations, mosaicClips: clips, usesAccentSelection: true,
            handleScale: 1 / max(0.001, magnification),
            selection: interactive && !isCropping && !isTyping ? editor.selected?.frame : nil,
            handles: interactive && !isCropping ? editor.selectionHandles : [],
            bendHandle: interactive && !isCropping ? editor.bendHandle : nil)
    }

    private static func clips(_ projections: [ScreenshotStitchMark.Projection]) -> [UUID: CGRect] {
        Dictionary(uniqueKeysWithValues: projections.compactMap { projection in
            projection.clip.map { (projection.annotation.id, $0) }
        })
    }

    func changed() {
        if styles.styles != editor.toolStyles { styles.styles = editor.toolStyles }
        objectWillChange.send()
        surface?.refresh()
    }

}

extension ScreenshotStitchAnnotationSession {
    // swiftlint:disable:next cyclomatic_complexity
    func perform(_ action: Toolbar.Action) {
        surface?.finishCounterNote()
        if !action.keepsTextEditing { surface?.finishText() }
        switch action {
        case let .tool(tool): selectTool(tool)
        case .undo, .redo: history(redo: action == .redo)
        case .crop:
            if isCropping { cancelCrop() } else { startCrop() }
        case let .cropAspect(aspect):
            cropAspect = aspect
            if let cropDraft, let bounds = geometry?.bounds {
                self.cropDraft = ScreenshotCropGeometry.centered(ratio: aspect.ratio(for: bounds.size),
                                                                  in: bounds, around: cropDraft)
            }
        case .applyCrop: finishCrop()
        case .resetCrop:
            model?.fitCanvas()
            cancelCrop()
        case .pickColor: isPickingColor.toggle()
        case .pin: onDeliver?(.pin)
        case .copyAndSave: onDeliver?(.copyAndSave)
        case let .followUp(action): onDeliver?(.followUp(action))
        case .toggleSensitivePanel: showSensitiveInfo()
        case .toggleUploadMenu, .upload, .confirmUpload, .dismissUploadPrompt, .openImageHostSettings:
            performUpload(action)
        case let .styleChange(began):
            if began { synchronize(); styleKey = UUID().uuidString }
            editor.apply(action)
            if !began {
                commit(key: styleKey)
                styleKey = nil
                model?.endCoalescingChanges()
                synchronize()
            }
        default:
            synchronize()
            editor.apply(action)
            commit(key: styleKey)
            surface?.updateTextStyle()
        }
        changed()
    }

    func deleteMark() {
        surface?.finishCounterNote()
        surface?.finishText()
        let tool = editor.selected?.tool
        if editor.deleteSelected() { commit(label: tool) }
        changed()
    }

    func takeFocusPoint() -> CGPoint? {
        defer { pendingFocus = nil }
        return pendingFocus
    }

    func locateImage(_ id: UUID) {
        guard let image = geometry?.images.first(where: { $0.id == id }) else { return }
        viewport?.center(CGPoint(x: image.visible.midX, y: image.visible.midY))
    }

    private func history(redo: Bool) {
        guard !editor.isDragging, !isCropping else { return }
        surface?.finishCounterNote()
        surface?.finishText()
        if editor.geometryRequest != nil { preparation.cancel(); editor.cancelGeometry() }
        if redo { model?.redo() } else { model?.undo() }
        synchronize()
    }

    private func startCrop() {
        guard model?.isEmpty == false else { return }
        isCropping = true
        cropAspect = .free
        cropDraft = nil
        model?.showUncroppedPreview(true)
    }

    func updatePreview(_ preview: ScreenshotStitchModel.Preview) {
        if geometry != preview.annotationGeometry, editor.geometryRequest != nil {
            preparation.cancel()
            editor.cancelGeometry()
        }
        synchronize()
        if isCropping, preview.showsUncroppedCanvas, cropDraft == nil {
            cropDraft = preview.canvasRect
                .offsetBy(dx: -preview.extent.minX, dy: -preview.extent.minY)
                .applying(CGAffineTransform(scaleX: 1 / preview.outputScale, y: 1 / preview.outputScale))
                .intersection(preview.annotationGeometry.bounds)
        }
    }

    private func finishCrop() {
        guard let cropDraft, let preview = model?.preview, preview.showsUncroppedCanvas else { return }
        let scale = preview.outputScale
        let rect = cropDraft.applying(CGAffineTransform(scaleX: scale, y: scale))
            .offsetBy(dx: preview.extent.minX, dy: preview.extent.minY)
        model?.endCoalescingChanges()
        model?.setCanvasRect(rect.integral)
        cancelCrop()
    }

    private func cancelCrop() {
        cropDraft = nil
        cropDrag = nil
        isCropping = false
        model?.showUncroppedPreview(false)
    }

    func updateZoom(_ scale: CGFloat) {
        if abs(zoom - scale) > 0.001 { zoom = scale }
    }

    func leaveEmptyCanvas() {
        if isCropping { cancelCrop() }
        if let tool = editor.tool { editor.selectTool(tool) }
        editor.deselect()
        isAnnotating = false
        baseline = []
    }

    func askToClose() { asksToClose = true }

    func answerClose(discard: Bool) {
        asksToClose = false
        if discard { onDiscard?() }
    }

    func close() {
        surface?.finishCounterNote()
        surface?.finishText()
        if isCropping { cancelCrop() }
        if isAnnotating { setAnnotating(false) }
        preparation.cancel()
        sensitiveInfo?.cancel()
    }
}

extension ScreenshotStitchAnnotationSession {
    // The panel routes keys here even when the mouse is over the strip or inspector.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func handleKey(_ event: NSEvent, typingInField: Bool) -> Bool {
        let code = event.keyCode
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .keyUp {
            if code == Key.space { isSpaceHeld = false }
            if keyNudge { keyNudge = false; model?.endCoalescingChanges() }
            return false
        }
        guard event.type == .keyDown else { return false }
        if asksToClose {
            if code == Key.escape || code == Key.returnKey || code == Key.enter { answerClose(discard: false) }
            return true
        }
        if flags == .command, code == 14, !typingInField || isTyping || surface?.isEditingCounterNote == true {
            setAnnotating(!isAnnotating)
            return true
        }
        if isTyping, surface?.commitTextIfRequested(event) == true { return true }
        guard !typingInField, !isTyping else { return false }
        if uploadFlow.isActive, let step = uploadFlow.handleKey(code, modifiers: flags,
            targets: uploadTargets(), uncovered: uncoveredCount) {
            applyUpload(step)
            changed()
            return true
        }
        if flags.contains(.command), (isAnnotating || isCropping),
           let step = ScreenshotLongImageCanvas.zoomStep(keyCode: code, characters: event.charactersIgnoringModifiers) {
            viewport?.zoom(step)
            return true
        }
        if code == Key.space, flags.isEmpty, isAnnotating || isCropping {
            isSpaceHeld = true
            return true
        }
        if code == Key.escape, flags.isEmpty {
            escape()
            changed()
            return true
        }
        if code == Key.keyX, flags.isEmpty, !event.isARepeat {
            perform(.crop)
            return true
        }
        if isCropping, code == Key.returnKey || code == Key.enter, flags.isEmpty {
            finishCrop()
            return true
        }
        if flags.isEmpty, code == Key.keyF, !event.isARepeat { onDeliver?(.pin); return true }
        if flags == .command, code == Key.keyS { onDeliver?(.save); return true }
        if flags == .command || flags == [.command, .shift], code == Key.keyZ {
            history(redo: flags.contains(.shift))
            changed()
            return true
        }
        if code == Key.returnKey || code == Key.enter {
            if flags.isEmpty { onDeliver?(.copy); return true }
            if flags == .option { onDeliver?(.copyAndSave); return true }
        }
        return handleMarkKey(code, flags: flags, repeating: event.isARepeat)
    }

    private func escape() {
        if isPickingColor {
            isPickingColor = false
        } else if isCropping {
            cancelCrop()
        } else if isAnnotating, editor.selectedID != nil {
            editor.deselect()
        } else if isAnnotating {
            setAnnotating(false)
        } else if model?.selection != nil {
            model?.selection = nil
        } else {
            onClose?()
        }
    }

    private func handleMarkKey(_ code: UInt16, flags: NSEvent.ModifierFlags, repeating: Bool) -> Bool {
        if let clipboard = ScreenshotAnnotationClipboardCommand(keyCode: code, modifiers: flags) {
            if isAnnotating, let bounds = geometry?.bounds,
               editor.handleClipboard(clipboard, in: bounds, isRepeat: repeating) {
                if clipboard == .copy, !repeating { copyMark() }
                commit()
                changed()
                return true
            }
            if clipboard == .copy, flags == .command { onDeliver?(.copy); return true }
        }
        guard !isCropping else { return false }
        if flags.isEmpty, let tool = ScreenshotAnnotationTool(keyCode: code), !repeating {
            selectTool(tool)
            return true
        }
        guard isAnnotating else { return false }
        if code == Key.delete || code == Key.forwardDelete, flags.isEmpty {
            deleteMark()
            return true
        } else if flags.isEmpty, editor.handleStyleKey(code) {
            surface?.updateTextStyle()
        } else if let selection = editor.selectedID, flags.isEmpty || flags == .shift,
                  let offset = ScreenshotOverlayView.nudgeOffset(for: code, modifiers: flags) {
            if !keyNudge { model?.endCoalescingChanges(); keyNudge = true }
            editor.nudgeSelected(by: offset)
            commit(key: "nudge.\(selection)")
            changed()
            return true
        } else {
            return false
        }
        commit()
        changed()
        return true
    }

    private func copyMark() {
        guard let selected = editor.selected, let preview = model?.preview,
              let mark = model?.marks.first(where: { $0.id == selected.id }) else { return }
        let shape = mark.project(in: preview.annotationGeometry)
        let frame = shape.reduce(CGRect.null) { $0.union($1.annotation.frame.intersection($1.clip ?? preview.annotationGeometry.bounds)) }
            .insetBy(dx: -6, dy: -6).intersection(preview.annotationGeometry.bounds)
        let bounds = preview.annotationGeometry.bounds
        guard !frame.isEmpty else { return }
        let source: CGImage
        if selected.isMosaic {
            // Put only the processed patches on the pasteboard, including at the edge of a mask.
            let width = Int(ceil(frame.width)), height = Int(ceil(frame.height))
            guard let layer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            layer.translateBy(x: -frame.minX, y: CGFloat(height) + frame.minY)
            layer.scaleBy(x: 1, y: -1)
            for part in shape {
                guard let mosaic = part.annotation.mosaic,
                      let patch = ScreenshotRenderer.mosaicPatch(for: mosaic, color: part.annotation.style.color,
                          source: preview.image, sourceFrame: bounds, crop: part.clip ?? bounds) else { continue }
                ScreenshotRenderer.drawImage(patch.image, in: patch.rect, context: layer)
            }
            guard let rendered = layer.makeImage() else { return }
            source = rendered
        } else {
            let width = Int(ceil(frame.width * preview.outputScale))
            let height = Int(ceil(frame.height * preview.outputScale))
            guard width * height <= 64_000_000,
                  let layer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            layer.translateBy(x: 0, y: CGFloat(height))
            layer.scaleBy(x: preview.outputScale, y: -preview.outputScale)
            layer.translateBy(x: -frame.minX, y: -frame.minY)
            ScreenshotRenderer.draw(selected, number: editor.document.counterNumber(of: selected.id) ?? 0, in: layer)
            guard let rendered = layer.makeImage() else { return }
            source = rendered
        }
        guard let data = NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:]),
              ScreenshotOutput().copy(data) else { return }
        notice = L("screenshot.stitch.copiedMark", L("screenshot.tool.\(selected.tool.rawValue)"))
    }
}

extension ScreenshotStitchAnnotationSession {
    var sensitivePanel: ScreenshotSensitiveInfoPanel.State? {
        guard let sensitiveInfo, scanImage === model?.preview?.image else { return nil }
        return sensitiveInfo.suggestions.panelState(crop: geometry?.bounds, annotations: sensitiveInfo.annotations())
    }

    func performSensitive(_ action: ScreenshotSensitiveInfoPanel.Action) {
        sensitiveInfo?.perform(action, crop: geometry?.bounds)
    }

    private func showSensitiveInfo() {
        if scanImage === model?.preview?.image, let sensitiveInfo {
            sensitiveInfo.setPanelShown(!sensitiveInfo.isPanelShown)
        } else {
            startSensitiveScan()
        }
    }

    private func startSensitiveScan() {
        guard let preview = model?.preview, !preview.showsUncroppedCanvas, model?.isRenderingAnnotationGeometry == false else { return }
        if scanImage === preview.image, sensitiveInfo != nil { return }
        sensitiveInfo?.cancel()
        let controller = ScreenshotSensitiveInfoController(scanner: sensitiveScanner)
        scanImage = preview.image
        sensitiveInfo = controller
        synchronize()
        controller.onChange = { [weak self] in self?.changed() }
        controller.annotations = { [weak self] in self?.editor.document.annotations ?? [] }
        controller.addMosaics = { [weak self] rects in
            guard let self else { return [] }
            self.synchronize()
            let ids = self.editor.addMosaics(over: rects)
            self.commit()
            return ids
        }
        controller.removeAnnotations = { [weak self] ids in
            guard let self else { return }
            self.synchronize()
            self.editor.removeAnnotations(ids)
            self.commit()
        }
        let scale = CGFloat(preview.image.width) / preview.annotationGeometry.bounds.width
        controller.scan(preview.image, scale: scale)
    }

    private var uncoveredCount: Int {
        guard scanImage === model?.preview?.image else { return 0 }
        return sensitiveInfo?.uncoveredCount(in: geometry?.bounds) ?? 0
    }

    private func performUpload(_ action: Toolbar.Action) {
        switch action {
        case .toggleUploadMenu: uploadFlow.toggleMenu(targets: uploadTargets())
        case let .upload(id):
            guard !uploadTargets().isEmpty else {
                applyUpload(uploadFlow.request(id, targets: [], uncovered: 0))
                return
            }
            startSensitiveScan()
            guard let controller = sensitiveInfo, let image = scanImage else { return }
            Task { [weak self, weak controller] in
                await controller?.waitForScan()
                guard let self, controller === self.sensitiveInfo, image === self.model?.preview?.image,
                      self.model?.isRenderingAnnotationGeometry == false else { return }
                self.applyUpload(self.uploadFlow.request(id, targets: self.uploadTargets(), uncovered: self.uncoveredCount))
                self.changed()
            }
        case let .confirmUpload(redact):
            guard scanImage === model?.preview?.image, model?.isRenderingAnnotationGeometry == false else {
                uploadFlow.dismiss()
                return
            }
            applyUpload(uploadFlow.confirm(redact: redact))
        case .dismissUploadPrompt: uploadFlow.dismiss()
        case .openImageHostSettings: applyUpload(uploadFlow.openSettings())
        default: break
        }
    }

    private func applyUpload(_ step: ScreenshotUploadFlow.Step) {
        switch step {
        case .none: break
        case .openSettings: onOpenImageHostSettings?()
        case let .upload(id, redact):
            if redact { performSensitive(.applyAll) }
            onDeliver?(.upload(hostID: id))
        }
    }
}
