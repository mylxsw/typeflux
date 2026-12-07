import AppKit

/// Inline plain text editor shared by the region and long-image canvases.
@MainActor
final class ScreenshotAnnotationTextView: NSTextView {
    let wrapWidth: CGFloat
    private let storage = NSTextStorage()
    private let origin: CGPoint
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?

    init(text: String, at origin: CGPoint, width: CGFloat, style: ScreenshotAnnotationStyle, fontSize: CGFloat) {
        self.origin = origin
        wrapWidth = max(1, width)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: wrapWidth, height: .greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        toolTip = L("screenshot.text.editKeys")
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainerInset = NSSize(width: 2, height: 2)
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        textContainer?.heightTracksTextView = false
        container.containerSize = CGSize(width: wrapWidth, height: .greatestFiniteMagnitude)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.borderColor = ScreenshotOverlayChromeView.accent.cgColor
        string = text
        apply(style: style, fontSize: fontSize)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(style: ScreenshotAnnotationStyle, fontSize: CGFloat) {
        font = ScreenshotAnnotation.font(size: fontSize, family: style.font)
        drawsBackground = true
        if style.textStyle == .background {
            backgroundColor = NSColor(cgColor: style.color.cgColor()) ?? .textBackgroundColor
            textColor = NSColor(cgColor: style.color.contrastingTextColor)
        } else {
            backgroundColor = .textBackgroundColor
            textColor = .textColor
        }
        insertionPointColor = textColor ?? .textColor
        fitText()
    }

    override func didChangeText() {
        super.didChangeText()
        fitText()
    }

    private func fitText() {
        guard let layoutManager, let textContainer, let font else { return }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let lineHeight = layoutManager.defaultLineHeight(for: font)
        let height = max(lineHeight, used.maxY, layoutManager.extraLineFragmentRect.maxY)
        // TextKit can count everything after a newline as used, up to the crop edge.
        // Keep short paragraphs snug against their ink while retaining the full wrapping limit.
        let inkWidth = used.width >= wrapWidth - 1 ? storage.boundingRect(
            with: textContainer.containerSize, options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).width : used.width
        let width = min(wrapWidth, max(font.pointSize * 4, ceil(inkWidth) + 1))
        frame = CGRect(x: origin.x - textContainerInset.width, y: origin.y - textContainerInset.height,
                       width: width + 2 * textContainerInset.width, height: ceil(height) + 2 * textContainerInset.height)
    }

    func commitIfRequested(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .keyDown, modifiers == .command,
           [ScreenshotOverlayView.Key.returnKey, ScreenshotOverlayView.Key.enter].contains(event.keyCode),
           !hasMarkedText() {
            onCommit?()
            return true
        }
        return false
    }

    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender) } else { onCancel?() }
    }
}
