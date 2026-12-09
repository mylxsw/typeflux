import AppKit
import ImageIO

/// Presentation around the flattened screenshot; all lengths are in the source display's points.
struct ScreenshotBeautification: Equatable {
    enum Background: String, CaseIterable {
        case transparent, white, charcoal, sky, mint, sunset, lavender
        case ocean, peach, graphite, sonoma, macBlue, radialSkyBlue

        var wallpaperURL: URL? {
            let name: String
            switch self {
            case .sonoma: name = "Sonoma.heic"
            case .macBlue: name = "Mac Blue.heic"
            case .radialSkyBlue: name = "Radial Sky Blue.heic"
            default: return nil
            }
            return URL(fileURLWithPath: "/System/Library/Desktop Pictures").appendingPathComponent(name)
        }

        static var availableCases: [Self] {
            allCases.filter { $0.wallpaperURL.map { FileManager.default.isReadableFile(atPath: $0.path) } ?? true }
        }

        var colors: [CGColor] {
            switch self {
            case .transparent: []
            case .white: [CGColor(gray: 1, alpha: 1)]
            case .charcoal: [CGColor(gray: 0.12, alpha: 1)]
            case .sky: [Self.color(0x5368ED), Self.color(0x74DDF0)]
            case .mint: [Self.color(0xC3EF96), Self.color(0x66D3F6)]
            case .sunset: [Self.color(0xFF737D), Self.color(0xFFD18B)]
            case .lavender: [Self.color(0x9267D9), Self.color(0xEABDEB)]
            case .ocean: [Self.color(0x0A284F), Self.color(0x2596A6)]
            case .peach: [Self.color(0xF7B99A), Self.color(0xF4DBB8)]
            case .graphite: [Self.color(0x202633), Self.color(0x677383)]
            case .sonoma: [Self.color(0x5A7891), Self.color(0xC59C76)]
            case .macBlue: [Self.color(0x112B70), Self.color(0x69A8E5)]
            case .radialSkyBlue: [Self.color(0x183B78), Self.color(0x78C8F0)]
            }
        }

        private static func color(_ rgb: Int) -> CGColor {
            CGColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                    green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    var isEnabled = false
    var background: Background = .mint
    var padding: CGFloat = 48
    var cornerRadius: CGFloat = 12
    var shadow: CGFloat = 0.3

    var normalized: Self {
        var result = self
        result.padding = Self.clamp(padding, to: 0 ... 160)
        result.cornerRadius = Self.clamp(cornerRadius, to: 0 ... 80)
        result.shadow = Self.clamp(shadow, to: 0 ... 1)
        return result
    }

    private static func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : range.lowerBound
    }
}

/// The preview and every output use the same compositor, after annotations and redactions are flattened.
enum ScreenshotBeautificationRenderer {
    private final class CachedWallpaper: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private static let wallpapers: NSCache<NSString, CachedWallpaper> = {
        let cache = NSCache<NSString, CachedWallpaper>()
        cache.totalCostLimit = 120 * 1024 * 1024
        return cache
    }()

    static func wallpaper(_ background: ScreenshotBeautification.Background, maxDimension: Int) -> CGImage? {
        guard let url = background.wallpaperURL, FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        let size = maxDimension <= 128 ? 128 : maxDimension <= 1200 ? 1200 : 4096
        let key = "\(url.path):\(size)" as NSString
        if let cached = wallpapers.object(forKey: key) { return cached.image }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: size
              ] as CFDictionary) else { return nil }
        wallpapers.setObject(CachedWallpaper(image), forKey: key, cost: image.width * image.height * 4)
        return image
    }

    static func canvasSize(for imageSize: CGSize, scale: CGFloat,
                           settings: ScreenshotBeautification) throws -> CGSize {
        guard scale.isFinite, scale > 0 else { throw ScreenshotExportError.encodingFailed }
        let padding = (settings.normalized.padding * scale).rounded()
        let width = imageSize.width + padding * 2
        let height = imageSize.height + padding * 2
        // Reject unreasonable allocations before converting to Int or asking Core Graphics for memory.
        guard width.isFinite, height.isFinite, width > 0, height > 0, width <= 65_536, height <= 65_536,
              width * height <= 100_000_000 else { throw ScreenshotExportError.encodingFailed }
        return CGSize(width: width, height: height)
    }

    /// Fills `canvas` with a background: a wallpaper scaled to cover it, a color or a gradient.
    /// The context's y axis points down.
    static func drawBackground(_ background: ScreenshotBeautification.Background, in canvas: CGRect,
                               context: CGContext) {
        let width = canvas.width, height = canvas.height
        let colors = background.colors
        if let wallpaper = wallpaper(background, maxDimension: Int(max(width, height))) {
            let factor = max(width / CGFloat(wallpaper.width), height / CGFloat(wallpaper.height))
            let imageRect = CGRect(x: canvas.minX + (width - CGFloat(wallpaper.width) * factor) / 2,
                                   y: canvas.minY + (height - CGFloat(wallpaper.height) * factor) / 2,
                                   width: CGFloat(wallpaper.width) * factor,
                                   height: CGFloat(wallpaper.height) * factor)
            context.saveGState()
            context.clip(to: canvas)
            ScreenshotRenderer.drawImage(wallpaper, in: imageRect, context: context)
            context.restoreGState()
        } else if colors.count == 1 {
            context.setFillColor(colors[0])
            context.fill(canvas)
        } else if let first = colors.first,
                  let gradient = CGGradient(colorsSpace: first.colorSpace, colors: colors as CFArray,
                                            locations: [0, 1]) {
            context.saveGState()
            context.clip(to: canvas)
            context.drawLinearGradient(gradient, start: canvas.origin, end: CGPoint(x: canvas.maxX, y: canvas.maxY),
                                       options: [])
            context.restoreGState()
        }
    }

    // swiftlint:disable function_parameter_count
    /// Draws `image` into `rect` with rounded corners (in pixels) and a soft shadow under it, kept
    /// inside `canvas`. The context's y axis points down.
    static func drawCard(_ image: CGImage, in rect: CGRect, cornerRadius: CGFloat, shadow: CGFloat, scale: CGFloat,
                         canvas: CGRect, context: CGContext) {
    // swiftlint:enable function_parameter_count
        let radius = max(0, min(cornerRadius, min(rect.width, rect.height) / 2))
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if shadow > 0 {
            context.saveGState()
            context.addRect(canvas)
            context.addPath(path)
            context.clip(using: .evenOdd)
            context.setShadow(offset: CGSize(width: 0, height: 6 * scale), blur: 18 * scale,
                              color: CGColor(gray: 0, alpha: shadow * 0.65))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
        }
        context.saveGState()
        context.addPath(path)
        context.clip()
        ScreenshotRenderer.drawImage(image, in: rect, context: context)
        context.restoreGState()
    }

    static func render(_ image: CGImage, scale: CGFloat, settings: ScreenshotBeautification) throws -> CGImage {
        guard settings.isEnabled else { return image }
        let settings = settings.normalized
        let size = try canvasSize(for: CGSize(width: image.width, height: image.height),
                                  scale: scale, settings: settings)
        let padding = (settings.padding * scale).rounded()
        let width = size.width, height = size.height
        guard let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: ScreenshotMosaicEffects.colorSpace(of: image),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ScreenshotExportError.encodingFailed }
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        drawBackground(settings.background, in: canvas, context: context)
        let rect = CGRect(x: padding, y: padding, width: CGFloat(image.width), height: CGFloat(image.height))
        drawCard(image, in: rect, cornerRadius: settings.cornerRadius * scale,
                 shadow: padding > 0 ? settings.shadow : 0, scale: scale, canvas: canvas, context: context)
        guard let result = context.makeImage() else { throw ScreenshotExportError.encodingFailed }
        return result
    }
}
