import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct AskLauncherPlaceholderLocalizationTests {


    @Test func everyLauncherLocalizationOmitsTheCommandHint() {
        let previousLanguage = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(previousLanguage) }
        for language in AppLanguage.allCases {
            AppLocalization.shared.setLanguage(language)
            #expect(!L("ask.launcher.placeholder").contains("/"))
            #expect(L("ask.input.placeholder").contains("/"))
            #expect(L("ask.followup.placeholder").contains("/"))
        }
    }
}
