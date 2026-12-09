import CoreGraphics
import Foundation

/// How several images are joined into one.
///
/// `gap` puts them in a frame: a background around them and space between them, every image with
/// the beautification's rounded corners and shadow, for sending a few related screenshots at once.
/// `seamless` joins them edge to edge with nothing around them, for content captured in parts.
struct ScreenshotStitchSettings: Equatable {
    enum Mode: String, CaseIterable {
        case gap, seamless
    }

    enum Arrangement: String, CaseIterable {
        case vertical, horizontal, grid
    }

    static let columnRange = 2 ... 6
    static let spacingRange: ClosedRange<CGFloat> = 0 ... 64

    var mode: Mode = .gap
    var arrangement: Arrangement = .vertical
    /// Images per row in a grid.
    var columns = 2
    /// Scales every image down to the narrowest (vertical, grid) or shortest (horizontal) one.
    var uniformSize = true
    /// Seamless and vertical only: drops a repeated header and the rows two neighbors share.
    var removesOverlap = true
    /// Points between images, with gaps.
    var spacing: CGFloat = 16
    /// Background, padding, corner radius and shadow, with the beautification's values and defaults.
    var frame = ScreenshotBeautification(isEnabled: true)

    var normalized: Self {
        var result = self
        result.columns = min(max(columns, Self.columnRange.lowerBound), Self.columnRange.upperBound)
        result.spacing = spacing.isFinite ? min(max(spacing, Self.spacingRange.lowerBound),
                                                Self.spacingRange.upperBound) : 16
        result.frame = frame.normalized
        result.frame.isEnabled = true
        return result
    }

    /// Spacing and padding in points; none without gaps.
    var effectiveSpacing: CGFloat { mode == .gap ? normalized.spacing : 0 }
    var effectivePadding: CGFloat { mode == .gap ? normalized.frame.padding : 0 }

    /// Whether overlap removal can apply: seamless, one above the other.
    var canRemoveOverlap: Bool { mode == .seamless && arrangement == .vertical }
    var removesOverlapNow: Bool { canRemoveOverlap && removesOverlap }
}

/// Remembers the last settings, so the next stitch starts where the last one ended. Images are not kept.
struct ScreenshotStitchSettingsStore {
    private static let key = "screenshot.stitch.settings"
    var defaults: UserDefaults = .standard

    // swiftlint:disable:next cyclomatic_complexity
    func load() -> ScreenshotStitchSettings {
        guard let values = defaults.dictionary(forKey: Self.key) else { return ScreenshotStitchSettings() }
        var settings = ScreenshotStitchSettings()
        if let raw = values["mode"] as? String, let mode = ScreenshotStitchSettings.Mode(rawValue: raw) {
            settings.mode = mode
        }
        if let raw = values["arrangement"] as? String,
           let arrangement = ScreenshotStitchSettings.Arrangement(rawValue: raw) {
            settings.arrangement = arrangement
        }
        if let columns = values["columns"] as? Int { settings.columns = columns }
        if let uniform = values["uniformSize"] as? Bool { settings.uniformSize = uniform }
        if let removes = values["removesOverlap"] as? Bool { settings.removesOverlap = removes }
        if let spacing = values["spacing"] as? Double { settings.spacing = CGFloat(spacing) }
        if let raw = values["background"] as? String,
           let background = ScreenshotBeautification.Background(rawValue: raw),
           ScreenshotBeautification.Background.availableCases.contains(background) {
            settings.frame.background = background
        }
        if let padding = values["padding"] as? Double { settings.frame.padding = CGFloat(padding) }
        if let radius = values["cornerRadius"] as? Double { settings.frame.cornerRadius = CGFloat(radius) }
        if let shadow = values["shadow"] as? Double { settings.frame.shadow = CGFloat(shadow) }
        return settings.normalized
    }

    func save(_ settings: ScreenshotStitchSettings) {
        let settings = settings.normalized
        defaults.set([
            "mode": settings.mode.rawValue,
            "arrangement": settings.arrangement.rawValue,
            "columns": settings.columns,
            "uniformSize": settings.uniformSize,
            "removesOverlap": settings.removesOverlap,
            "spacing": Double(settings.spacing),
            "background": settings.frame.background.rawValue,
            "padding": Double(settings.frame.padding),
            "cornerRadius": Double(settings.frame.cornerRadius),
            "shadow": Double(settings.frame.shadow)
        ] as [String: Any], forKey: Self.key)
    }
}
