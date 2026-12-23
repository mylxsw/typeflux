import CoreGraphics
import Foundation

/// How several images are joined into one.
///
/// `gap` puts them in a frame: a background around them and space between them, every image with
/// the beautification's rounded corners and shadow, for sending a few related screenshots at once.
/// `seamless` joins them edge to edge with nothing around them, for content captured in parts.
struct ScreenshotStitchSettings: Equatable {
    /// A user-picked solid background color, stored in sRGB components.
    struct CustomColor: Equatable {
        var red: Double
        var green: Double
        var blue: Double
        var alpha: Double

        init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        init?(components: [Double]) {
            guard components.count == 4 else { return nil }
            self.init(red: components[0], green: components[1], blue: components[2], alpha: components[3])
        }

        var normalized: Self {
            Self(red: Self.clamp(red), green: Self.clamp(green), blue: Self.clamp(blue), alpha: Self.clamp(alpha))
        }

        var components: [Double] { [red, green, blue, alpha] }

        var cgColor: CGColor {
            let color = normalized
            return CGColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green),
                           blue: CGFloat(color.blue), alpha: CGFloat(color.alpha))
        }

        private static func clamp(_ value: Double) -> Double {
            value.isFinite ? min(max(value, 0), 1) : 0
        }
    }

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
    /// Seamless keeps white by default; its own background can be chosen like the gap mode's.
    var seamlessBackground: ScreenshotBeautification.Background = .white
    /// A solid custom color for the gap background, overriding `frame.background` while set.
    var customBackgroundColor: CustomColor?
    /// A solid custom color for the seamless background, overriding `seamlessBackground` while set.
    var seamlessCustomColor: CustomColor?

    var normalized: Self {
        var result = self
        result.columns = min(max(columns, Self.columnRange.lowerBound), Self.columnRange.upperBound)
        result.spacing = spacing.isFinite ? min(max(spacing, Self.spacingRange.lowerBound),
                                                Self.spacingRange.upperBound) : 16
        result.frame = frame.normalized
        result.frame.isEnabled = true
        result.customBackgroundColor = customBackgroundColor?.normalized
        result.seamlessCustomColor = seamlessCustomColor?.normalized
        return result
    }

    /// Spacing and padding in points; none without gaps.
    var effectiveSpacing: CGFloat { mode == .gap ? normalized.spacing : 0 }
    var effectivePadding: CGFloat { mode == .gap ? normalized.frame.padding : 0 }

    /// The chosen background in the current mode, ignoring any custom color override.
    var backgroundPreset: ScreenshotBeautification.Background {
        mode == .gap ? frame.background : seamlessBackground
    }

    /// The custom color in the current mode, if one overrides the preset background.
    var backgroundCustomColor: CustomColor? {
        mode == .gap ? customBackgroundColor : seamlessCustomColor
    }

    var backgroundIsTransparent: Bool {
        backgroundCustomColor == nil && backgroundPreset == .transparent
    }

    mutating func setBackgroundPreset(_ background: ScreenshotBeautification.Background) {
        switch mode {
        case .gap:
            frame.background = background
            customBackgroundColor = nil
        case .seamless:
            seamlessBackground = background
            seamlessCustomColor = nil
        }
    }

    mutating func setCustomBackground(_ color: CustomColor?) {
        switch mode {
        case .gap: customBackgroundColor = color
        case .seamless: seamlessCustomColor = color
        }
    }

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
        if let components = values["customBackgroundColor"] as? [Double],
           let color = ScreenshotStitchSettings.CustomColor(components: components) {
            settings.customBackgroundColor = color
        }
        if let raw = values["seamlessBackground"] as? String,
           let background = ScreenshotBeautification.Background(rawValue: raw),
           ScreenshotBeautification.Background.availableCases.contains(background) {
            settings.seamlessBackground = background
        }
        if let components = values["seamlessCustomColor"] as? [Double],
           let color = ScreenshotStitchSettings.CustomColor(components: components) {
            settings.seamlessCustomColor = color
        }
        if let padding = values["padding"] as? Double { settings.frame.padding = CGFloat(padding) }
        if let radius = values["cornerRadius"] as? Double { settings.frame.cornerRadius = CGFloat(radius) }
        if let shadow = values["shadow"] as? Double { settings.frame.shadow = CGFloat(shadow) }
        return settings.normalized
    }

    func save(_ settings: ScreenshotStitchSettings) {
        let settings = settings.normalized
        var values: [String: Any] = [
            "mode": settings.mode.rawValue,
            "arrangement": settings.arrangement.rawValue,
            "columns": settings.columns,
            "uniformSize": settings.uniformSize,
            "removesOverlap": settings.removesOverlap,
            "spacing": Double(settings.spacing),
            "background": settings.frame.background.rawValue,
            "seamlessBackground": settings.seamlessBackground.rawValue,
            "padding": Double(settings.frame.padding),
            "cornerRadius": Double(settings.frame.cornerRadius),
            "shadow": Double(settings.frame.shadow)
        ]
        if let custom = settings.customBackgroundColor { values["customBackgroundColor"] = custom.components }
        if let custom = settings.seamlessCustomColor { values["seamlessCustomColor"] = custom.components }
        defaults.set(values, forKey: Self.key)
    }
}
