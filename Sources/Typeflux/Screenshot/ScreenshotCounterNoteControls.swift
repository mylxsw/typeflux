// swiftlint:disable file_length
import AppKit

@MainActor
final class ScreenshotCounterNoteControls {
    enum EditAction {
        case commit, cancel, clear, next, previous
    }

    var onEdit: ((UUID, Bool) -> Void)?
    var onChange: (() -> Void)?
    var onAction: ((EditAction) -> Void)?

    private let chip = NoteButton()
    private let toggle = NoteButton()
    private let preview = NSScrollView()
    private let footer = NotePreview()
    private weak var overlay: NSView?
    private var card: NoteEditor?
    private var isExpanded = false
    private var editingFromRow = false
    private var sampledCrop: CGRect?
    private var dark = false
    private var lastNotes: [ScreenshotCounterNote] = []
    private var lastLayout: ScreenshotCounterNoteLayout?
    private(set) var exportHeight: CGFloat = 0

    var editingID: UUID? { card?.id }
    var draft: String? { card?.input.string }
    var isEditorFocused: Bool {
        guard let input = card?.input else { return false }
        return input.window?.firstResponder === input
    }

    var hasMarkedText: Bool { card?.input.hasMarkedText() == true }

    init(in view: NSView, footerIn document: NSView? = nil) {
        overlay = view
        preview.borderType = .noBorder
        preview.drawsBackground = false
        preview.hasVerticalScroller = true
        preview.autohidesScrollers = true
        if let document {
            footer.clipsToBounds = true
            document.addSubview(footer)
            footer.isHidden = true
        } else {
            preview.documentView = footer
        }
        chip.styleAsOverlayPill()
        toggle.styleAsOverlayPill()
        let controls: [NSView] = [preview, chip, toggle]
        for control in controls {
            control.isHidden = true
            view.addSubview(control)
        }
        toggle.actionBlock = { [weak self] in
            guard let self else { return }
            isExpanded.toggle()
            onChange?()
        }
        footer.onEdit = { [weak self] id in self?.onEdit?(id, true) }
    }

    func open(id: UUID, label: String, color: ScreenshotAnnotationStyle.Color, text: String, fromRow: Bool) {
        guard let overlay else { return }
        let editor = NoteEditor(id: id, label: label, color: color, text: text)
        card = editor
        editingFromRow = fromRow
        editor.onChange = { [weak self] in self?.onChange?() }
        editor.onAction = { [weak self] action in self?.onAction?(action) }
        editor.input.onBlur = { [weak self, weak editor] in
            // AppKit must finish changing the responder before we remove its view.
            Task { @MainActor in
                guard let self, let editor, self.card === editor,
                      editor.window?.firstResponder !== editor.input else { return }
                self.onAction?(.commit)
            }
        }
        overlay.addSubview(editor, positioned: .above, relativeTo: nil)
    }

    func focusEditor() {
        guard let input = card?.input else { return }
        input.window?.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location: (input.string as NSString).length, length: 0))
    }

    func close() {
        let editor = card
        card = nil
        editor?.removeFromSuperview()
    }

    func hidePreview() {
        chip.isHidden = true
        toggle.isHidden = true
        preview.isHidden = true
        if preview.documentView == nil { footer.isHidden = true }
        isExpanded = false
    }

    func sampleBackground(from display: ScreenSnapshot.Display, crop: CGRect) {
        guard sampledCrop != crop else { return }
        sampledCrop = crop
        dark = (try? ScreenshotImageExporter.crop(display, to: crop)).map {
            ScreenshotCounterNoteLayout.prefersDarkBackground($0, scale: display.scale)
        } ?? false
    }

    func layoutDocumentFooter(notes: [ScreenshotCounterNote], below image: CGRect, dark: Bool) -> CGFloat {
        let layout = measure(notes, width: image.width)
        footer.isHidden = notes.isEmpty
        if !notes.isEmpty {
            footer.setFrameOrigin(CGPoint(x: image.minX, y: image.maxY))
            footer.update(layout, dark: dark, editingID: editingID)
        }
        return layout.size.height
    }

    func layoutDocumentEditor(near selected: ScreenshotAnnotation?) {
        guard let overlay else { return }
        let bounds = overlay.bounds
        let footerFrame = footer.isHidden ? CGRect.null : footer.convert(footer.bounds, to: overlay)
        let visibleSelection = selected.flatMap { bounds.intersects($0.frame) ? $0 : nil }
        placeChip(near: visibleSelection, in: bounds, avoiding: [footerFrame])
        placeEditor(near: selected, in: bounds, avoiding: .null, previewFrame: footerFrame)
    }

    /// Returns the region the toolbar should avoid, including the preview when it fits.
    func layout(notes: [ScreenshotCounterNote], crop: CGRect, selected: ScreenshotAnnotation?,
                avoidingToolbar: (CGRect) -> CGRect) -> CGRect {
        guard let bounds = overlay?.bounds else { return crop }
        let layout = measure(notes, width: crop.width)
        let below = CGRect(x: crop.minX, y: crop.maxY, width: crop.width, height: layout.size.height)
        let extended = crop.union(below)
        let toolbarHeight = avoidingToolbar(crop).height
        let fits = below.maxY <= bounds.maxY - 6 && (
            extended.maxY + toolbarHeight + 8 <= bounds.maxY
                || crop.minY - toolbarHeight - 8 >= bounds.minY
        ) && !avoidingToolbar(extended).intersects(below)
        let collapsed = !notes.isEmpty && !fits
        if !collapsed { isExpanded = false }
        let reserved = !notes.isEmpty && fits ? extended : crop
        let toolbar = avoidingToolbar(reserved)
        toggle.isHidden = !collapsed
        if collapsed {
            let count = notes.count { !$0.isPlaceholder }
            let title = isExpanded ? L("screenshot.counterNote.hidePreview")
                : L("screenshot.counterNote.showPreview", count)
            toggle.setPillTitle(title)
            let size = toggle.frame.size
            let left = crop.maxX - size.width - 8
            let anchors = [CGPoint(x: left, y: crop.maxY - size.height - 8),
                           CGPoint(x: left, y: toolbar.minY - size.height - 6),
                           CGPoint(x: left, y: toolbar.maxY + 6)]
            toggle.frame = Self.placed(size, at: anchors, in: bounds, avoiding: [toolbar])
        }
        let previewFrame = isExpanded
            ? ScreenshotCounterNoteLayout.expandedPreviewFrame(
                crop: crop, bounds: bounds, toggle: toggle.frame, toolbar: toolbar, contentHeight: layout.size.height
            )
            : (collapsed || notes.isEmpty ? nil : below)
        preview.isHidden = previewFrame == nil
        if let previewFrame {
            preview.frame = previewFrame
            if isExpanded { preview.scrollerStyle = .overlay }
            footer.update(layout, dark: dark, editingID: editingID)
        }
        let expandedPreview = isExpanded ? previewFrame ?? .null : .null
        placeChip(near: selected, in: bounds,
                  avoiding: [toolbar, toggle.isHidden ? .null : toggle.frame, expandedPreview])
        if chip.frame.intersects(expandedPreview) { chip.isHidden = true }
        placeEditor(near: selected, in: bounds, avoiding: toolbar, previewFrame: previewFrame ?? .null)
        return reserved
    }

    private func measure(_ notes: [ScreenshotCounterNote], width: CGFloat) -> ScreenshotCounterNoteLayout {
        if let lastLayout, lastLayout.size.width == width, lastNotes == notes { return lastLayout }
        let layout = ScreenshotCounterNoteLayout(notes: notes, width: width)
        lastNotes = notes
        lastLayout = layout
        let committed = notes.filter { !$0.isPlaceholder }
        exportHeight = committed.count == notes.count ? layout.size.height
            : ScreenshotCounterNoteLayout(notes: committed, width: width).size.height
        return layout
    }

    private func placeChip(near selected: ScreenshotAnnotation?, in bounds: CGRect, avoiding obstacles: [CGRect]) {
        guard let selected, editingID == nil else { chip.isHidden = true; return }
        chip.isHidden = false
        let title = selected.counterNote == nil ? L("screenshot.counterNote.add") : L("screenshot.counterNote.edit")
        chip.setPillTitle(title)
        chip.actionBlock = { [weak self] in self?.onEdit?(selected.id, false) }
        let size = chip.frame.size
        var frame = selected.frame
        if selected.style.counterShape == .bubble {
            let tail = ScreenshotRenderer.counterTail(in: frame, angle: selected.style.counterAngle)
            frame = frame.union(tail.boundingBoxOfPath)
        }
        let centered = frame.midY - size.height / 2
        let anchors = [
            CGPoint(x: frame.maxX + 10, y: centered),
            CGPoint(x: frame.minX - 10 - size.width, y: centered),
            CGPoint(x: frame.midX - size.width / 2, y: frame.minY - size.height - 8),
            CGPoint(x: frame.midX - size.width / 2, y: frame.maxY + 8)
        ]
        chip.frame = Self.placed(size, at: anchors, in: bounds, avoiding: obstacles + [frame])
    }

    private func placeEditor(near selected: ScreenshotAnnotation?, in bounds: CGRect, avoiding toolbar: CGRect,
                             previewFrame: CGRect) {
        guard let card, let selected, let overlay, bounds.width > 66, bounds.height > 91 else { return }
        let size = card.fit(width: min(320, bounds.width - 16), maxHeight: min(206, bounds.height - 16))
        let frame = selected.frame
        var anchors = [
            CGPoint(x: frame.midX - 24, y: frame.maxY + 10),
            CGPoint(x: frame.midX - 24, y: frame.minY - size.height - 10),
            CGPoint(x: frame.maxX + 12, y: frame.midY - size.height / 2),
            CGPoint(x: frame.minX - size.width - 12, y: frame.midY - size.height / 2)
        ]
        var obstacles = [toolbar, frame]
        if !previewFrame.isNull {
            obstacles.append(previewFrame)
            if editingFromRow, let row = footer.noteLayout?.rows.first(where: { $0.note.id == card.id }) {
                let rect = footer.convert(row.frame, to: overlay).intersection(previewFrame)
                if rect.intersects(bounds) {
                    let rowTop = preview.isHidden ? rect.minY : previewFrame.minY
                    anchors.insert(CGPoint(x: rect.minX, y: rowTop - size.height - 8), at: 0)
                }
            }
        }
        card.frame = Self.placed(size, at: anchors, in: bounds, avoiding: obstacles)
    }

    private static func placed(_ size: CGSize, at origins: [CGPoint], in bounds: CGRect, avoiding obstacles: [CGRect]) -> CGRect {
        let frames = origins.map { clamped(CGRect(origin: $0, size: size), to: bounds) }
        return frames.first { frame in !obstacles.contains(where: { $0.intersects(frame) }) }
            ?? frames.first { !$0.intersects(obstacles[0]) } ?? frames[0]
    }

    private static func clamped(_ frame: CGRect, to bounds: CGRect) -> CGRect {
        let inset = bounds.insetBy(dx: 6, dy: 6)
        return CGRect(x: max(inset.minX, min(frame.minX, inset.maxX - frame.width)),
                      y: max(inset.minY, min(frame.minY, inset.maxY - frame.height)),
                      width: min(frame.width, inset.width), height: min(frame.height, inset.height))
    }

}

private final class NoteButton: NSButton {
    var actionBlock: (() -> Void)?

    init() {
        super.init(frame: .zero)
        bezelStyle = .roundRect
        controlSize = .small
        font = .systemFont(ofSize: 12, weight: .medium)
        target = self
        action = #selector(invoke)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func invoke() { actionBlock?() }

    func styleAsOverlayPill() {
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = CGColor(gray: 0.15, alpha: 0.94)
        layer?.cornerRadius = 6
    }

    func setPillTitle(_ title: String) {
        if attributedTitle.string != title {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white
            ]
            attributedTitle = NSAttributedString(string: title, attributes: attributes)
            let textWidth = attributedTitle.size().width
            setFrameSize(NSSize(width: ceil(textWidth) + 18, height: 24))
        }
    }
}

private final class NotePreview: NSView {
    var onEdit: ((UUID) -> Void)?
    private(set) var noteLayout: ScreenshotCounterNoteLayout?
    private var dark = false
    private var editingID: UUID?
    private var buttons: [NoteButton] = []
    override var isFlipped: Bool { true }

    func update(_ layout: ScreenshotCounterNoteLayout, dark: Bool, editingID: UUID?) {
        guard noteLayout != layout || self.dark != dark || self.editingID != editingID else { return }
        let previousRows = noteLayout?.rows.map { $0.note.id }
        noteLayout = layout
        self.dark = dark
        self.editingID = editingID
        setFrameSize(layout.size)
        if previousRows != layout.rows.map({ $0.note.id }) {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = layout.rows.map { row in
                let button = NoteButton()
                button.title = ""
                button.isBordered = false
                button.actionBlock = { [weak self] in self?.onEdit?(row.note.id) }
                addSubview(button)
                return button
            }
        }
        for (row, button) in zip(layout.rows, buttons) {
            button.frame = row.frame.insetBy(dx: -4, dy: -3)
            button.setAccessibilityLabel(L("screenshot.counterNote.row", row.note.label, row.note.text))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        noteLayout?.draw(in: context, dark: dark, dirtyRect: dirtyRect, editingID: editingID)
    }
}

private final class NoteInput: NSTextView {
    var onBlur: (() -> Void)?

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onBlur?()
        return true
    }
}

private final class NoteEditor: NSVisualEffectView, NSTextViewDelegate {
    let id: UUID
    let input = NoteInput(frame: .zero)
    var onChange: (() -> Void)?
    var onAction: ((ScreenshotCounterNoteControls.EditAction) -> Void)?
    private let scroll = NSScrollView()
    private let placeholder = NSTextField(labelWithString: L("screenshot.counterNote.placeholder"))
    private let hint = NSTextField(labelWithString: L("screenshot.counterNote.keys"))
    private let done = NoteButton()
    private let clear = NoteButton()

    init(id: UUID, label: String, color: ScreenshotAnnotationStyle.Color, text: String) {
        self.id = id
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        input.drawsBackground = false
        input.isRichText = false
        input.importsGraphics = false
        input.allowsUndo = true
        input.isVerticallyResizable = true
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.lineFragmentPadding = 0
        input.textContainerInset = NSSize(width: 0, height: 2)
        input.font = .systemFont(ofSize: 14)
        input.string = text
        input.delegate = self
        input.setAccessibilityLabel(L("screenshot.counterNote.field", label))
        scroll.documentView = input
        placeholder.font = input.font
        placeholder.textColor = .placeholderTextColor
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        done.title = L("screenshot.counterNote.done")
        done.refusesFirstResponder = true
        done.actionBlock = { [weak self] in self?.onAction?(.commit) }
        clear.title = L("screenshot.counterNote.clear")
        clear.refusesFirstResponder = true
        clear.actionBlock = { [weak self] in self?.onAction?(.clear) }
        let views: [NSView] = [NoteBadgeView(label: label, color: color), scroll, placeholder, hint, clear, done]
        views.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        return target === placeholder ? input : target
    }

    func fit(width: CGFloat, maxHeight: CGFloat) -> CGSize {
        let fieldWidth = max(1, width - 50)
        if scroll.frame.width != fieldWidth { scroll.setFrameSize(NSSize(width: fieldWidth, height: 27)) }
        if input.frame.width != fieldWidth {
            input.setFrameSize(NSSize(width: fieldWidth, height: max(27, input.frame.height)))
        }
        let textHeight: CGFloat
        if let manager = input.layoutManager, let container = input.textContainer {
            manager.ensureLayout(for: container)
            textHeight = max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY) + 4
        } else {
            textHeight = 27
        }
        let visibleHeight = min(maxHeight - 48, max(27, ceil(textHeight)))
        scroll.frame = CGRect(x: 39, y: 11, width: fieldWidth, height: visibleHeight)
        placeholder.frame = CGRect(x: 39, y: 13, width: fieldWidth, height: 18)
        placeholder.isHidden = !input.string.isEmpty
        done.sizeToFit()
        clear.sizeToFit()
        clear.isHidden = input.string.isEmpty
        done.setFrameOrigin(CGPoint(x: width - done.frame.width - 10, y: visibleHeight + 21))
        clear.setFrameOrigin(CGPoint(x: done.frame.minX - clear.frame.width - 4, y: done.frame.minY))
        let hintEnd = clear.isHidden ? done.frame.minX : clear.frame.minX
        hint.frame = CGRect(x: 12, y: visibleHeight + 24, width: max(0, hintEnd - 16), height: 18)
        return CGSize(width: width, height: visibleHeight + 48)
    }

    func textDidChange(_ notification: Notification) { onChange?() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) {
                textView.insertText("\n", replacementRange: textView.selectedRange())
            } else {
                onAction?(.commit)
            }
        case #selector(NSResponder.insertTab(_:)): onAction?(.next)
        case #selector(NSResponder.insertBacktab(_:)): onAction?(.previous)
        case #selector(NSResponder.cancelOperation(_:)): onAction?(.cancel)
        default: return false
        }
        return true
    }
}

private final class NoteBadgeView: NSView {
    private let label: String
    private let color: ScreenshotAnnotationStyle.Color

    init(label: String, color: ScreenshotAnnotationStyle.Color) {
        self.label = label
        self.color = color
        super.init(frame: CGRect(x: 10, y: 10, width: 23, height: 23))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ScreenshotCounterNoteLayout.drawBadge(label, color: color, in: bounds.insetBy(dx: 1, dy: 1),
                                              dark: dark, context: context)
    }
}
