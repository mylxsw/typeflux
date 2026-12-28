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
}
