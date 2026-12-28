import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct SettingsSidebarChromeTests {
    private typealias UI = SettingsBehaviorTestSupport

    @Test(arguments: InterfaceStyle.allCases, [false, true])
    func chatIdentitySignsInDirectly(style: InterfaceStyle, compact: Bool) async throws {
        try await UI.withFixture { settings in
            settings.appLanguage = .simplifiedChinese
            AppLocalization.shared.setLanguage(.simplifiedChinese)
            let auth = AuthState(loadStoredToken: { nil }, loadStoredRefreshToken: { nil },
                                 loadStoredUserProfile: { nil }, clearStoredSession: {})
            let fixture = try AskTestFixture(authenticated: false)
            defer { fixture.model.resetSession() }
            var logins = 0
            var settingsOpened = 0
            fixture.model.onSignIn = { logins += 1 }
            let footer = SidebarAccountFooter(
                auth: auth, compact: compact, defaults: settings.defaults,
                onSignIn: { logins += 1 }, onOpenAccount: {},
                onOpenSettings: { settingsOpened += 1 }, signedOutIdentitySignsIn: true
            ) {
                AskLocalModeIdentity(model: fixture.model)
            }
            .environment(\.interfaceStyle, style)
            .background(AskTheme.sidebarSurface)
            for width in [240.0, 480.0] {
                for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                    try await UI.withWindow(footer, width: width, height: 56.5) { window, host in
                        window.appearance = NSAppearance(named: appearance)
                        try await UI.wait { identityIsButton(in: host) }
                        #expect(!UI.contains("Typeflux Cloud", in: host))
                        #expect(!UI.contains(L("ask.local.identity.storage"), in: host))
                        #expect(!UI.contains(L("ask.local.identity.localMode"), in: host))
                        #expect(signInButtons(in: host) == 0)
                        let identity = try UI.button(L("ask.local.identity"), in: host)
                        let bounds = window.convertToScreen(host.convert(host.bounds, to: nil))
                        #expect(identity.frame.height >= 28)
                        #expect(identity.frame.minX >= bounds.minX - 1 && identity.frame.maxX <= bounds.maxX + 1)
                        let previousLogins = logins
                        try identity.press()
                        #expect(logins == previousLogins + 1)
                        #expect(!UI.contains(L("ask.local.card.body"), in: host))
                        #expect((window.childWindows ?? []).isEmpty)
                        let previousSettings = settingsOpened
                        try UI.button(L("sidebar.settingsAccessibility"), in: host).press()
                        #expect(settingsOpened == previousSettings + 1)
                    }
                }
            }
            #expect(settings.defaults.double(forKey: AskCloudPromo.dismissedKey) == 0)
        }
    }

    @Test(arguments: InterfaceStyle.allCases)
    func `chat footer keeps login and settings reachable after dismissal`(style: InterfaceStyle) async throws {
        try await UI.withFixture { settings in
            var logins = 0
            var settingsOpened = 0
            func footer(compact: Bool) -> some View {
                SidebarAccountFooter(auth: AuthState.shared, compact: compact, defaults: settings.defaults,
                                     onSignIn: { logins += 1 }, onOpenAccount: {},
                                     onOpenSettings: { settingsOpened += 1 }).environment(\.interfaceStyle, style)
            }
            try await UI.withWindow(footer(compact: false), width: 256, height: 280) { _, host in
                try await UI.wait { UI.contains("Typeflux Cloud", in: host) }
                // The card owns the only sign-in action; the settings identity only shows status.
                #expect(signInButtons(in: host) == 1)
                #expect(!identityIsButton(in: host))
                #expect(UI.contains(L("ask.local.identity.localMode"), in: host))
                for feature in AskCloudPromo.features {
                    #expect(UI.contains(L(feature.key), in: host))
                }
                try UI.button(L("ask.cloudPromo.signIn"), in: host).press()
                #expect(logins == 1)
                try UI.button(L("ask.cloudPromo.dismiss"), in: host).press()
                try await UI.wait { !UI.contains("Typeflux Cloud", in: host) }
                #expect(settings.defaults.double(forKey: AskCloudPromo.dismissedKey) > 0)
                // Closing the card leaves a footer pill as the one sign-in action.
                #expect(signInButtons(in: host) == 1)
                try UI.button(L("ask.cloudPromo.signIn"), in: host).press()
                #expect(logins == 2)
                try UI.button(L("sidebar.settingsAccessibility"), in: host).press()
                #expect(settingsOpened == 1)
            }
            // Both windows share this dismissal preference, including newly opened footers.
            try await UI.withWindow(footer(compact: true), width: 256, height: 56.5) { window, host in
                #expect(!UI.contains("Typeflux Cloud", in: host))
                #expect(UI.contains(L("ask.local.identity"), in: host))
                let bounds = window.convertToScreen(host.convert(host.bounds, to: nil))
                for label in [L("ask.cloudPromo.signIn"), L("sidebar.settingsAccessibility")] {
                    let button = try UI.button(label, in: host)
                    #expect(button.frame.minX >= bounds.minX - 1 && button.frame.maxX <= bounds.maxX + 1)
                    #expect(button.frame.height >= 28)
                }
                try UI.button(L("ask.cloudPromo.signIn"), in: host).press()
                #expect(logins == 3)
            }
        }
    }

    @Test(arguments: InterfaceStyle.allCases)
    func `dismissal updates both open sidebar footers`(style: InterfaceStyle) async throws {
        try await UI.withFixture { settings in
            var localModeOpened = 0
            let settingsFooter = SidebarAccountFooter(
                auth: AuthState.shared, compact: false, defaults: settings.defaults,
                onSignIn: {}, onOpenAccount: {}
            ).environment(\.interfaceStyle, style)
            let chatFooter = SidebarAccountFooter(
                auth: AuthState.shared, compact: false, defaults: settings.defaults,
                onSignIn: {}, onOpenAccount: {}, onOpenSettings: {}
            ) {
                AskSignedOutIdentity(detail: "Chat local mode") { localModeOpened += 1 }
            }.environment(\.interfaceStyle, style)
            try await UI.withWindow(settingsFooter, width: 256, height: 280) { _, settingsHost in
                try await UI.withWindow(chatFooter, width: 256, height: 280) { _, chatHost in
                    try await UI.wait {
                        UI.contains("Typeflux Cloud", in: settingsHost) && UI.contains("Typeflux Cloud", in: chatHost)
                    }
                    #expect(!UI.contains(L("sidebar.settingsAccessibility"), in: settingsHost))
                    #expect(UI.contains(L("sidebar.settingsAccessibility"), in: chatHost))
                    try UI.button(L("ask.cloudPromo.dismiss"), in: settingsHost).press()
                    try await UI.wait {
                        !UI.contains("Typeflux Cloud", in: settingsHost) && !UI.contains("Typeflux Cloud", in: chatHost)
                    }
                    try UI.button(L("ask.local.identity"), in: chatHost).press()
                    #expect(localModeOpened == 1)
                    #expect(signInButtons(in: settingsHost) == 1 && signInButtons(in: chatHost) == 1)
                    #expect(!UI.contains(L("sidebar.settingsAccessibility"), in: settingsHost))
                    #expect(UI.contains(L("sidebar.settingsAccessibility"), in: chatHost))
                }
            }
        }
    }

    @Test(arguments: InterfaceStyle.allCases)
    func `shared footer owns login transitions and account identity`(style: InterfaceStyle) async throws {
        try await UI.withFixture { settings in
            let auth = AuthState(loadStoredToken: { nil }, loadStoredRefreshToken: { nil },
                                 loadStoredUserProfile: { nil }, clearStoredSession: {})
            var logins = 0
            let footer = SidebarAccountFooter(
                auth: auth, compact: false, defaults: settings.defaults,
                onSignIn: { logins += 1 }, onOpenAccount: {}
            ).environment(\.interfaceStyle, style)
            try await UI.withWindow(footer, width: 256, height: 280) { _, host in
                try await UI.wait { UI.contains("Typeflux Cloud", in: host) }
                #expect(!UI.contains(L("sidebar.settingsAccessibility"), in: host))
                auth.userProfile = UserProfile(id: "u", email: "demir@example.com", name: "Demir Von",
                                               status: 1, provider: "google", createdAt: "", updatedAt: "")
                auth.isLoggedIn = true
                try await UI.wait { UI.contains("Demir Von", in: host) && !UI.contains("Typeflux Cloud", in: host) }
                #expect(!UI.contains(L("ask.local.identity"), in: host))
                auth.userProfile = nil
                try await UI.wait { UI.contains(L("sidebar.appName"), in: host) }
                #expect(signInButtons(in: host) == 0)
                #expect(!UI.contains(L("sidebar.settingsAccessibility"), in: host))
                auth.isLoggedIn = false
                try await UI.wait { UI.contains("Typeflux Cloud", in: host) && UI.contains(L("ask.local.identity"), in: host) }
                try UI.button(L("ask.cloudPromo.signIn"), in: host).press()
                #expect(logins == 1)
                #expect(settings.defaults.double(forKey: AskCloudPromo.dismissedKey) == 0)
            }
        }
    }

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
