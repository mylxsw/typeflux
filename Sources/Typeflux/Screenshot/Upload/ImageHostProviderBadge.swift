import AppKit
import SwiftUI

extension ImageHostProvider {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat((tint >> 16) & 0xFF) / 255, green: CGFloat((tint >> 8) & 0xFF) / 255,
                blue: CGFloat(tint & 0xFF) / 255, alpha: 1)
    }

    var color: Color { Color(nsColor: nsColor) }
}

/// The provider's letters on its colour, as in the host list, menus and clipboard entries.
struct ImageHostProviderBadge: View {
    let provider: ImageHostProvider
    var size: CGFloat = 26
    /// On a coloured card header the badge is white with the provider colour as text.
    var onColor = false

    var body: some View {
        Text(verbatim: provider.badge)
            .font(.system(size: size * (provider.badge.count > 2 ? 0.3 : 0.38), weight: .heavy))
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .foregroundStyle(onColor ? provider.color : .white)
            .frame(width: size, height: size)
            .background(onColor ? Color.white : provider.color,
                        in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityLabel(provider.displayName)
    }
}
