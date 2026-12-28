import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct SettingsSidebarChromeTests {
    private typealias UI = SettingsBehaviorTestSupport

}

private extension SettingsSidebarChromeTests {
    func signInButtons(in host: NSView) -> Int {
        UI.elements(in: host).filter {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == L("ask.cloudPromo.signIn")
        }.count
    }

    /// The settings identity is status, not a button, so find it by label alone.
    func identity(in host: NSView) throws -> SettingsBehaviorTestSupport.Element {
        try #require(UI.elements(in: host).first { $0.text == L("ask.local.identity") },
                     "Missing signed-out identity")
    }

    func identityIsButton(in host: NSView) -> Bool {
        UI.elements(in: host).contains {
            $0.role == NSAccessibility.Role.button.rawValue && $0.label == L("ask.local.identity")
        }
    }
}
