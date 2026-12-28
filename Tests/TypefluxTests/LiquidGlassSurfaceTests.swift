import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Shared Liquid Glass surfaces", .serialized, .exclusiveUIState)
@MainActor
struct LiquidGlassSurfaceTests {
    @Test func stylesPersistAndClassicOverridesPinnedMaterials() throws {
        let defaults = try #require(UserDefaults(suiteName: "styles-" + UUID().uuidString))
        let settings = SettingsStore(defaults: defaults)
        let observer = InterfaceStyleObserver(settings: settings)
        #expect(InterfaceStyle.allCases == [.frosted, .liquidGlass, .classic])
        for style in InterfaceStyle.allCases {
            settings.interfaceStyle = style
            #expect(observer.style == style)
            #expect(SettingsStore(defaults: defaults).interfaceStyle == style)
            #expect(try JSONDecoder().decode(InterfaceStyle.self, from: JSONEncoder().encode(style)) == style)
            for material in [AskGlassMaterial.liquidGlass, .visualEffect, .opaque] {
                #expect(AskGlassBackground.effectiveMaterial(material, reduceTransparency: false,
                                                            increasedContrast: false, style: style)
                    == (style == .classic ? .opaque : material))
                #expect(AskGlassBackground.effectiveMaterial(material, reduceTransparency: true,
                                                            increasedContrast: false, style: style) == .opaque)
                #expect(AskGlassBackground.effectiveMaterial(material, reduceTransparency: false,
                                                            increasedContrast: true, style: style) == .opaque)
            }
        }
    }

    private func makeWindow(_ view: some View, dark: Bool, size: NSSize, highContrast: Bool = false) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: highContrast
            ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            : (dark ? .darkAqua : .aqua))
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        window.center()
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func captureRegion(_ window: NSWindow, to file: URL) throws {
        let frame = window.frame
        let top = NSScreen.screens[0].frame.maxY - frame.maxY
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-R", "\(Int(frame.minX)),\(Int(top)),\(Int(frame.width)),\(Int(frame.height))", file.path]
        try capture.run()
        capture.waitUntilExit()
        #expect(capture.terminationStatus == 0)
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private func centerColor(_ window: NSWindow) throws -> NSColor {
        let host = try #require(window.contentView)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
            .usingColorSpace(.sRGB))
    }

    private func capture(_ window: NSWindow, to file: URL) throws {
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
        try capture.run()
        capture.waitUntilExit()
        #expect(capture.terminationStatus == 0)
    }
}
