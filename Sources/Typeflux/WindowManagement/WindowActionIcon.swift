import SwiftUI

struct WindowActionIcon: View {
    let action: WindowAction

    var body: some View {
        Canvas { context, size in
            let border = CGRect(x: 0.5, y: 0.5, width: size.width - 1, height: size.height - 1)
            let interior = border.insetBy(dx: 1.5, dy: 1.5)
            let region = action.region()
            let fill = CGRect(x: interior.minX + region.minX * interior.width,
                              y: interior.minY + region.minY * interior.height,
                              width: region.width * interior.width, height: region.height * interior.height)
            context.stroke(Path(roundedRect: border, cornerRadius: 2), with: .foreground, lineWidth: 1)
            context.fill(Path(roundedRect: fill, cornerRadius: 1), with: .foreground)
        }
        .frame(width: 18, height: 14)
        .accessibilityHidden(true)
    }
}
