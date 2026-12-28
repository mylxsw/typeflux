import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Translation panel settings UI", .exclusiveUIState)
@MainActor
struct AskTranslationPanelSettingsViewTests {
    @Test func `translation shortcuts and position update their settings`() async throws {
        _ = NSApplication.shared
        let savedLanguage = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(savedLanguage) }
        AppLocalization.shared.setLanguage(.simplifiedChinese)
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        defer { NSApp.accessibilitySetValue(false, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) }
        let fixture = TranslationPanelFixture()
        defer { fixture.clean() }
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let size = CGSize(width: 840, height: 660)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let view = AskTranslationPanelSettingsView(model: fixture.model.configuration)
                .padding(24).frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(StudioTheme.background).environment(\.colorScheme, name == "dark" ? .dark : .light)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(origin: .zero, size: size)
            window.contentView = host
            window.setContentSize(size)
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil); window.close() }
            try await Task.sleep(for: .milliseconds(150))
            let controls = SettingsBehaviorTestSupport.elements(in: window)
            #expect(AppHotkeyAction.translation == [.translate, .screenshotTranslation])
            for action in AppHotkeyAction.translation {
                let description = L("hotkeys.action." + action.rawValue + ".subtitle")
                _ = try #require(controls.first {
                    $0.text == action.title && $0.value("accessibilityHelp") as? String == description
                })

                let button = try #require(controls.first {
                    $0.value("accessibilityIdentifier") as? String == "ask.translation.shortcut." + action.rawValue
                })
                try button.press()
                try button.press()
            }
            let mouse = try #require(controls.first {
                $0.value("accessibilityIdentifier") as? String == "ask.translation.panel.position.mouse"
            })
            try mouse.press()
            #expect(fixture.settings.askTranslationSettings.panelPosition == .mouse)
        }
    }
}
