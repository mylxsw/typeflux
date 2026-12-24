import CoreGraphics
import Foundation

/// Draws the joined image in one pass into a context of the final size; no intermediate full-size
/// copies. The preview uses the same code with small copies of the images, so what is shown is what
/// is copied or saved.
enum ScreenshotStitchRenderer {
    /// One image and the rows cut from it.
    struct Piece {
        var image: CGImage
        var trimTop: Int = 0
        var trimBottom: Int = 0

        /// The rows that stay; never empty.
        var visibleRows: Range<Int> {
            let top = min(max(trimTop, 0), image.height - 1)
            let bottom = min(max(trimBottom, 0), image.height - top - 1)
            return top ..< image.height - bottom
        }

        var visibleSize: CGSize { CGSize(width: image.width, height: visibleRows.count) }

        var visibleImage: CGImage? {
            let rows = visibleRows
            if rows.count == image.height { return image }
            return image.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: image.width, height: rows.count))
        }
    }

    /// The layout for `pieces`, with every trim already applied.
    static func layout(_ pieces: [Piece], settings: ScreenshotStitchSettings, scale: CGFloat,
                       maxDimension: CGFloat = ScreenshotStitchLayout.maxDimension,
                       manualFrames: [CGRect?] = [],
                       customCanvas: ScreenshotStitchCanvas? = nil) -> ScreenshotStitchLayout {
        ScreenshotStitchLayout.make(sizes: pieces.map(\.visibleSize), settings: settings, scale: scale,
                                    maxDimension: maxDimension, manualFrames: manualFrames,
                                    customCanvas: customCanvas)
    }

    static func render(_ pieces: [Piece], settings: ScreenshotStitchSettings, scale: CGFloat,
                       maxDimension: CGFloat = ScreenshotStitchLayout.maxDimension,
                       manualFrames: [CGRect?] = [],
                       customCanvas: ScreenshotStitchCanvas? = nil) throws -> CGImage {
        let layout = layout(pieces, settings: settings, scale: scale, maxDimension: maxDimension,
                            manualFrames: manualFrames, customCanvas: customCanvas)
        return try render(pieces, layout: layout, settings: settings, scale: scale)
    }

    /// - Parameter exportRect: the part of the layout that is exported while the canvas is being resized: only it
    ///   has a background, and the images outside it are dimmed. `nil` when all of it is.
    static func render(_ pieces: [Piece], layout: ScreenshotStitchLayout, settings: ScreenshotStitchSettings,
                       scale: CGFloat, exportRect: CGRect? = nil) throws -> CGImage {
        let settings = settings.normalized
        let width = Int(layout.canvas.width), height = Int(layout.canvas.height)
        guard !pieces.isEmpty, pieces.count == layout.frames.count, width > 0, height > 0,
              width * height <= 268_435_456 else { throw ScreenshotExportError.encodingFailed }
        let space = pieces.first.map { ScreenshotMosaicEffects.colorSpace(of: $0.image) }
            ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ScreenshotExportError.encodingFailed }
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let pixelScale = max(scale, 1) * layout.reduction
        drawBackground(settings, in: exportRect ?? canvas, context: context)
        switch settings.mode {
        case .gap:
            let shadow = settings.effectivePadding > 0 || settings.effectiveSpacing > 0 ? settings.frame.shadow : 0
            for (piece, frame) in zip(pieces, layout.frames) {
                guard let image = piece.visibleImage else { continue }
                ScreenshotBeautificationRenderer.drawCard(image, in: frame,
                                                          cornerRadius: settings.frame.cornerRadius * pixelScale,
                                                          shadow: shadow, scale: pixelScale, canvas: canvas,
                                                          context: context)
            }
        case .seamless:
            for (piece, frame) in zip(pieces, layout.frames) {
                guard let image = piece.visibleImage else { continue }
                ScreenshotRenderer.drawImage(image, in: frame, context: context)
            }
        }
        if let exportRect { dim(outside: exportRect, in: canvas, context: context) }
        guard let result = context.makeImage() else { throw ScreenshotExportError.encodingFailed }
        return result
    }

    /// Darkens what is drawn outside `rect`; empty pixels stay empty.
    private static func dim(outside rect: CGRect, in canvas: CGRect, context: CGContext) {
        context.saveGState()
        context.addRect(canvas)
        context.addRect(rect.intersection(canvas))
        context.clip(using: .evenOdd)
        context.setBlendMode(.sourceAtop)
        context.setFillColor(CGColor(gray: 0, alpha: 0.5))
        context.fill(canvas)
        context.restoreGState()
    }

    /// A custom solid color, a wallpaper scaled to cover, a color or a gradient; the same choice
    /// applies in both modes, with the mode's own default preset.
    private static func drawBackground(_ settings: ScreenshotStitchSettings, in canvas: CGRect,
                                       context: CGContext) {
        if let custom = settings.backgroundCustomColor {
            context.setFillColor(custom.cgColor)
            context.fill(canvas)
        } else {
            ScreenshotBeautificationRenderer.drawBackground(settings.backgroundPreset, in: canvas, context: context)
        }
    }

    /// The most common scale among the images, so most of them keep their sharpness.
    static func outputScale(_ scales: [CGFloat]) -> CGFloat {
        let counts = Dictionary(grouping: scales.map { max(1, ($0 * 2).rounded() / 2) }, by: { $0 }).mapValues(\.count)
        return counts.max { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }?.key ?? 1
    }

    /// A copy no larger than `maxDimension` pixels on its longest side, and the factor applied.
    static func thumbnail(of image: CGImage, maxDimension: Int) -> (image: CGImage, factor: CGFloat) {
        let longest = max(image.width, image.height)
        guard longest > maxDimension else { return (image, 1) }
        let factor = CGFloat(maxDimension) / CGFloat(longest)
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: ScreenshotMosaicEffects.colorSpace(of: image),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return (image, 1) }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let copy = context.makeImage() else { return (image, 1) }
        return (copy, CGFloat(width) / CGFloat(image.width))
    }
}
