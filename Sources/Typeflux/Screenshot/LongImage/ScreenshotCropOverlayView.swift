import AppKit

/// Draws the crop over an opened image, in the image's points. While cropping: the box with the
/// capture selection's accent outline, round handles and size label, the rest darkened. After
/// cropping: only the darkened outside and a thin outline, so the kept part stands out.
/// It never takes the mouse; the canvas under it does.
@MainActor
final class ScreenshotCropOverlayView: NSView {
    struct Model: Equatable {
        /// The box being adjusted.
        var draft: CGRect?
        /// The crop in effect.
        var applied: CGRect?
        /// Pixels per point, for the size label.
        var scale: CGFloat = 1
    }

    var model = Model() {
        didSet { if model != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Lines and handles keep their size on screen whatever the zoom.
    private var zoom: CGFloat { max(enclosingScrollView?.magnification ?? 1, 0.05) }

    override func draw(_ dirtyRect: NSRect) {
        guard let rect = model.draft ?? model.applied, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let unit = 1 / zoom
        context.saveGState()
        context.addRect(dirtyRect)
        context.addRect(rect)
        context.setFillColor(NSColor.black.withAlphaComponent(model.draft == nil ? 0.55 : 0.45).cgColor)
        context.fillPath(using: .evenOdd)
        context.restoreGState()
        guard model.draft != nil else {
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.7).cgColor)
            context.setLineWidth(unit)
            context.stroke(rect.insetBy(dx: -unit / 2, dy: -unit / 2))
            return
        }
        context.setStrokeColor(ScreenshotOverlayChromeView.accent.cgColor)
        context.setLineWidth(1.5 * unit)
        context.stroke(rect)
        let radius = 4 * unit
        for (_, point) in ScreenshotCropGeometry.handlePoints(of: rect) {
            let dot = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(NSColor.white.cgColor)
            context.fillEllipse(in: dot)
            context.setStrokeColor(ScreenshotOverlayChromeView.accent.cgColor)
            context.setLineWidth(1.5 * unit)
            context.strokeEllipse(in: dot)
        }
        drawSizeLabel(for: rect, unit: unit)
    }

    /// "1170 × 1392" above the box, or inside it at the top when there is no room above.
    private func drawSizeLabel(for rect: CGRect, unit: CGFloat) {
        let text = Self.sizeText(rect, scale: model.scale)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11 * unit, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let padding = CGSize(width: 7 * unit, height: 3 * unit)
        var box = CGRect(x: rect.minX, y: rect.minY - size.height - padding.height * 2 - 6 * unit,
                         width: size.width + padding.width * 2, height: size.height + padding.height * 2)
        if box.minY < bounds.minY { box.origin.y = rect.minY + 6 * unit; box.origin.x += 6 * unit }
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5 * unit, yRadius: 5 * unit).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + padding.width, y: box.minY + padding.height),
                                withAttributes: attributes)
    }

    static func sizeText(_ rect: CGRect, scale: CGFloat) -> String {
        "\(Int((rect.width * scale).rounded())) × \(Int((rect.height * scale).rounded()))"
    }
}
