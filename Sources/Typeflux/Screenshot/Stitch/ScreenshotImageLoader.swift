import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image opened from a file, ready for the editor or a stitch.
struct ScreenshotLoadedImage {
    var image: CGImage
    /// Pixels per point, from the file's resolution: 144 dpi is a 2× screenshot.
    var scale: CGFloat
    var url: URL?
    /// The file's type, to write it back in the same format.
    var type: UTType?

    var name: String { url?.lastPathComponent ?? "" }
}

enum ScreenshotImageLoadError: Error, Equatable {
    case unreadable
    /// More pixels than the editor handles; the count is in megapixels.
    case tooLarge(Int)
}

/// Reads still images with ImageIO: the first frame, upright, with its resolution.
enum ScreenshotImageLoader {
    /// More than this many pixels is refused, so one huge file cannot exhaust memory.
    static let maxPixels = 100_000_000

    /// Formats opened as images; ImageIO reads more, but these are the ones worth offering.
    static let contentTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .gif, .bmp, .webP]

    /// Formats written back in place by "Replace original"; others are saved as a PNG copy.
    static let writableTypes: [UTType] = [.png, .jpeg, .heic, .tiff]

    static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }

    static func load(_ url: URL) throws -> ScreenshotLoadedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw ScreenshotImageLoadError.unreadable }
        var loaded = try load(source)
        loaded.url = url
        return loaded
    }

    static func load(_ data: Data) throws -> ScreenshotLoadedImage {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options)
        else { throw ScreenshotImageLoadError.unreadable }
        return try load(source)
    }

    private static func load(_ source: CGImageSource) throws -> ScreenshotLoadedImage {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { throw ScreenshotImageLoadError.unreadable }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard width > 0, height > 0 else { throw ScreenshotImageLoadError.unreadable }
        guard width * height <= maxPixels else {
            throw ScreenshotImageLoadError.tooLarge(width * height / 1_000_000)
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        // A thumbnail as large as the image itself is the cheapest way to get it upright.
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: max(width, height)] as CFDictionary
        let image: CGImage?
        if orientation == 1 {
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true]
                as CFDictionary)
        } else {
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        }
        guard let image else { throw ScreenshotImageLoadError.unreadable }
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        return ScreenshotLoadedImage(image: image, scale: scale(from: properties), url: nil, type: type)
    }

    /// A small upright copy for lists, read without decoding the whole image.
    /// The longest side a thumbnail needs so its shortest side still fills a `side`-pixel square;
    /// very long images stop at `limit`.
    static func longestSide(filling side: Int, width: Int, height: Int, limit: Int? = nil) -> Int {
        let short = max(min(width, height), 1), long = max(width, height)
        return max(side, min(limit ?? side * 6, side * long / short))
    }

    /// A thumbnail whose shortest side fills a `side`-pixel square.
    static func thumbnail(_ url: URL, filling side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? side
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? side
        return thumbnail(url, maxPixelSize: longestSide(filling: side, width: width, height: height))
    }

    /// The upright size in pixels, read from the header; nil when the file is not an image.
    static func pixelSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, width > 0,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, height > 0
        else { return nil }
        // Orientations 5 to 8 lie on their side.
        let isSideways = ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) > 4
        return isSideways ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    static func thumbnail(_ url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: maxPixelSize] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    /// The newest image files in `directory`, newest first.
    static func recentImages(in directory: URL, limit: Int, fileManager: FileManager = .default) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                               options: [.skipsHiddenFiles]) else { return [] }
        let dated = urls.compactMap { url -> (URL, Date)? in
            guard isImage(url), let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }
        return dated.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// 72 dpi per point; 1× when the file says nothing or something odd.
    static func scale(from properties: [CFString: Any]) -> CGFloat {
        let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
            ?? (properties[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 72
        let scale = (dpi / 72 * 2).rounded() / 2
        return scale.isFinite ? CGFloat(min(max(scale, 1), 4)) : 1
    }

    /// Encodes for writing back over `url`: the same format when it can be written, otherwise nil.
    static func encode(_ image: CGImage, scale: CGFloat, as type: UTType) -> Data? {
        guard writableTypes.contains(where: { type.conforms(to: $0) }) else { return nil }
        if type.conforms(to: .png) { return try? ScreenshotImageExporter.png(image, scale: scale) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { return nil }
        let dpi = 72 * max(scale, 1)
        let properties = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi,
                          kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
