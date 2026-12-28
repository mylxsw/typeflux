import Foundation
import Testing
@testable import Typeflux

@Suite("Shortcut diagnostics localization", .serialized, .exclusiveUIState)
@MainActor
struct ShortcutLatencyUITests {
    @Test func `feature roles and shortcut stages have localized labels`() {
        for role in FeatureRole.allCases {
            let key = "shortcutDiagnostics.role." + role.rawValue
            #expect(L(key) != key)
        }
        for stage in ShortcutLatencyStage.allCases {
            let key = "shortcutDiagnostics.stage." + stage.rawValue
            #expect(L(key) != key)
        }
    }
    @Test func `health hang and shortcut labels are available in every locale`() throws {
        for locale in ["en", "zh-Hans", "zh-Hant", "ja", "ko"] {
            let path = try #require(Bundle.module.path(forResource: locale, ofType: "lproj")
                ?? Bundle.module.path(forResource: locale.lowercased(), ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            for key in ["diagnostics.export", "diagnostics.overview", "diagnostics.invalidRange",
                        "diagnostics.timeNote", "diagnostics.hangNote", "diagnostics.resources",
                        "diagnostics.health", "diagnostics.hangSamples", "diagnostics.module", "diagnostics.status"]
                + DiagnosticsTimeRange.allCases.map({ "diagnostics.range." + $0.rawValue }) {
                #expect(bundle.localizedString(forKey: key, value: nil, table: nil) != key)
            }
            for stage in ShortcutLatencyStage.allCases {
                let key = "shortcutDiagnostics.stage." + stage.rawValue
                #expect(bundle.localizedString(forKey: key, value: nil, table: nil) != key)
            }
        }
    }
}
