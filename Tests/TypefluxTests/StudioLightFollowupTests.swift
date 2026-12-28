import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Studio light v4 follow-up", .serialized, .exclusiveUIState)
@MainActor
struct StudioLightFollowupTests {
    @Test(arguments: [InterfaceStyle.liquidGlass, .classic])
    func `sidebar promo uses the content card fill in light`(style: InterfaceStyle) async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            let backdrop = Color(red: 0.2, green: 0.4, blue: 0.6)
            let actual = try await render(AskCloudPromoCard(onSignIn: {}, onDismiss: {}), style: style,
                                          dark: false, backdrop: backdrop)
            let expected = try await render(StudioTheme.cardFill, style: style,
                                            dark: false, backdrop: backdrop)
            try expectPixel(actual, expected, x: 274, y: 90)
            // Both actions remain reachable after restyling the card.
            var signedIn = false, dismissed = false
            try await SettingsBehaviorTestSupport.withWindow(
                AskCloudPromoCard(onSignIn: { signedIn = true }, onDismiss: { dismissed = true })
            ) { _, host in
                try SettingsBehaviorTestSupport.button(L("ask.cloudPromo.signIn"), in: host).press()
                try SettingsBehaviorTestSupport.button(L("ask.cloudPromo.dismiss"), in: host).press()
                #expect(signedIn && dismissed)
            }
            _ = try await render(AskCloudPromoCard(onSignIn: {}, onDismiss: {}), style: style, dark: true)
        }
    }

    @Test(arguments: [InterfaceStyle.liquidGlass, .classic])
    func `related chips use a white fill and keep lookup actions`(style: InterfaceStyle) async throws {
        try await SettingsBehaviorTestSupport.withFixture { _ in
            for label in [nil, "", "plural"] as [String?] {
                var lookedUp = false
                let chip = AskWordBookRelatedChip(word: "delivery speed", label: label) { lookedUp = true }
                let size = NSHostingView(rootView: chip).fittingSize
                let inset = Int((280 - size.width) / 2) + 4
                let light = try await render(chip, style: style, dark: false)
                let white = try await render(Color.white, style: style, dark: false)
                // Empty horizontal padding inside the chip, away from its outline.
                try expectPixel(light, white, x: inset, y: 90)
                let dark = try await render(chip, style: style, dark: true)
                let original = try await render(Color.clear.frame(width: size.width, height: size.height)
                    .askWordBookControl(), style: style, dark: true)
                try expectPixel(dark, original, x: inset, y: 90)
                try await SettingsBehaviorTestSupport.withWindow(chip) { _, host in
                    let button = try #require(SettingsBehaviorTestSupport.elements(in: host).first {
                        $0.role == NSAccessibility.Role.button.rawValue
                    })
                    try button.press()
                    #expect(lookedUp)
                }
            }
        }
    }

    private func render(_ view: some View, style: InterfaceStyle, dark: Bool,
                        backdrop: Color = .black) async throws -> NSBitmapImageRep {
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 280, height: 180),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.frame(width: 280, height: 180)
            .environment(\.interfaceStyle, style).environment(\.colorScheme, dark ? .dark : .light)
            .background(backdrop))
        window.contentView = host
        window.orderFront(nil)
        defer { window.contentView = nil; window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private func expectPixel(_ actual: NSBitmapImageRep, _ expected: NSBitmapImageRep, x: Int, y: Int) throws {
        let scale = actual.pixelsWide / 280
        let lhs = try #require(actual.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
        let rhs = try #require(expected.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
        #expect(abs(lhs.redComponent - rhs.redComponent) < 0.002)
        #expect(abs(lhs.greenComponent - rhs.greenComponent) < 0.002)
        #expect(abs(lhs.blueComponent - rhs.blueComponent) < 0.002)
    }
}
