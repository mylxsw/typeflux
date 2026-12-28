import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Tool permission settings", .serialized, .exclusiveUIState)
@MainActor
struct AskToolPermissionsSettingsTests {
    @Test func revisitingPermissionsSkipsUnrelatedCapabilityIO() {
        let suite = "permission-reload-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        var dependencyReads = 0
        var statusUpdates = 0
        let view = AskToolsSettingsView(
            settings: settings,
            owner: { dependencyReads += 1; return "fixture" },
            pane: .permissions,
            onStatusesChange: { _ in statusUpdates += 1 },
            permissions: AgentAutomationPermissions(
                accessibilityGranted: { dependencyReads += 1; return false },
                screenRecordingGranted: { dependencyReads += 1; return false },
                requestAccessibility: {}, requestScreenRecording: {}))
        for _ in 0..<5 { view.reload() }
        #expect(dependencyReads == 0)
        #expect(statusUpdates == 0)
        #expect(!settings.toolPermissionEntries.isEmpty)
    }

    @Test func permissionLabelsAreLocalizedAndNavigationUsesTheSharedPane() {
        #expect(AgentSettingsPane.permissions.group == .capabilities)
        for language in [AppLanguage.simplifiedChinese, .english] {
            AppLocalization.shared.setLanguage(language)
            for entry in AskToolAuthorization.builtins {
                #expect(!entry.title.hasPrefix("agent.permissions."))
                #expect(!entry.toolTitle.hasPrefix("agent.permissions."))
                #expect(!entry.detail.hasPrefix("agent.permissions."))
                #expect(entry.detail != L("agent.permissions.help.unknown", entry.tool, entry.action))
            }
            let unknown = AskToolAuthorizationEntry(tool: "custom_tool", action: "custom_action", effect: .unknown)
            #expect(unknown.detail.contains("custom_tool"))
            #expect(unknown.detail.contains("custom_action"))
            for permission in AskToolPermission.allCases { #expect(!permission.title.hasPrefix("agent.permissions.")) }
            #expect(!AgentSettingsPane.permissions.title.isEmpty)
        }
    }

}
