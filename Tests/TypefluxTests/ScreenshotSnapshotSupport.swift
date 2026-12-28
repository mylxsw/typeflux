import AppKit
import UniformTypeIdentifiers
@testable import Typeflux

/// Pictures of the screenshot editor for reviews: a made-up app window marked up with the real
/// renderer, the region's outline, and the real toolbar under it. Written as PNGs only when
/// `TYPEFLUX_SCREENSHOT_SNAPSHOTS` names a directory; otherwise only rendered.
@MainActor
enum ScreenshotSnapshotSupport {
    static let environmentKey = "TYPEFLUX_SCREENSHOT_SNAPSHOTS"
    static let screenSize = CGSize(width: 760, height: 420)

    /// Where the sample window's content is, in its points, so marks can be put on it.
    enum Layout {
        static let title = CGRect(x: 40, y: 32, width: 360, height: 30)
        static let rows: [CGRect] = (0 ..< 5).map { CGRect(x: 160, y: 96 + CGFloat($0) * 40, width: 300, height: 22) }
        static let phone = rows[1]
        static let email = rows[2]
        static let address = rows[3]
        static let amount = rows[4]
        static let chart = CGRect(x: 40, y: 310, width: 380, height: 90)
        static let primaryButton = CGRect(x: 500, y: 316, width: 120, height: 34)
        static let secondaryButton = CGRect(x: 500, y: 360, width: 120, height: 34)
    }

    private static let labels = ["Name", "Phone", "Email", "Address", "Total"]
    private static let values = ["Alex Chen", "138 0013 8000", "alex.chen@example.com", "100 Century Ave, Floor 21",
                                 "$ 98.00"]

    /// An order page in a dark app: a title, five rows, a bar chart and two buttons.
    static func sampleScreen() -> CGImage {
        let width = Int(screenSize.width), height = Int(screenSize.height)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(CGColor(srgbRed: 0.09, green: 0.094, blue: 0.11, alpha: 1))
        context.fill(CGRect(origin: .zero, size: screenSize))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        func text(_ string: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular,
                  color: NSColor = NSColor(white: 0.9, alpha: 1)) {
            (string as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                                  .foregroundColor: color])
        }
        text("Order #TF-20261011-0832", at: Layout.title.origin, size: 22, weight: .bold)
        text("2026-10-11 09:32 · Paid · Pro yearly", at: CGPoint(x: 40, y: 64), size: 13,
             color: NSColor(white: 0.6, alpha: 1))
        for (index, row) in Layout.rows.enumerated() {
            text(labels[index], at: CGPoint(x: 40, y: row.minY + 2), size: 14, color: NSColor(white: 0.6, alpha: 1))
            text(values[index], at: row.origin, size: 15, weight: .medium)
            context.setFillColor(CGColor(gray: 1, alpha: 0.08))
            context.fill(CGRect(x: 40, y: row.maxY + 9, width: 680, height: 1))
        }
        context.setFillColor(CGColor(gray: 1, alpha: 0.05))
        context.addPath(CGPath(roundedRect: Layout.chart, cornerWidth: 10, cornerHeight: 10, transform: nil))
        context.fillPath()
        context.setFillColor(CGColor(srgbRed: 0.18, green: 0.55, blue: 1, alpha: 1))
        for (index, value) in [0.4, 0.62, 0.48, 0.8, 0.55, 0.92, 0.7].enumerated() {
            let barHeight = CGFloat(value) * 60
            context.fill(CGRect(x: Layout.chart.minX + 16 + CGFloat(index) * 50, y: Layout.chart.maxY - 10 - barHeight,
                                width: 34, height: barHeight))
        }
        context.addPath(CGPath(roundedRect: Layout.primaryButton, cornerWidth: 8, cornerHeight: 8, transform: nil))
        context.fillPath()
        text("Download", at: CGPoint(x: Layout.primaryButton.minX + 28, y: Layout.primaryButton.minY + 8), size: 14,
             weight: .semibold, color: .white)
        context.setFillColor(CGColor(gray: 1, alpha: 0.1))
        context.addPath(CGPath(roundedRect: Layout.secondaryButton, cornerWidth: 8, cornerHeight: 8, transform: nil))
        context.fillPath()
        text("Refund", at: CGPoint(x: Layout.secondaryButton.minX + 36, y: Layout.secondaryButton.minY + 8),
             size: 14, weight: .semibold)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    /// The sample window as a 1× display, for the renderer.
    static func sampleDisplay() -> ScreenSnapshot.Display {
        ScreenSnapshot.Display(id: 1, frame: CGRect(origin: .zero, size: screenSize), scale: 1, image: sampleScreen())
    }

    /// Writes a raster produced by the screenshot algorithm for opt-in diagnostics.
    static func write(_ image: CGImage, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment[environmentKey] else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let png = AskAttachmentFixture.encode(image, type: .png)
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }
}
