import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct AccountViewRenderingTests {
    @Test func accountFixtureWithoutASessionIsSignedOut() {
        let auth = AuthState(loadStoredToken: { nil }, loadStoredRefreshToken: { nil },
                             loadStoredUserProfile: { nil }, saveStoredToken: { _, _ in },
                             saveStoredUserProfile: { _ in }, clearStoredSession: {})
        #expect(!auth.isLoggedIn)
    }

    @Test func helpSectionLinksAreWellFormed() {
        let contact = AccountHelpSection.contactURL
        #expect(contact?.scheme == "mailto")
        #expect(contact?.absoluteString.contains(AccountHelpSection.contactAddress) == true)
        #expect(AccountHelpSection.privacyURL.host == "typeflux.app")
        #expect(AccountCreditBreakdownView.title(.voice) != AccountCreditBreakdownView.title(.ask))
        #expect(AccountCreditBreakdownView.title(.rewrite) != AccountCreditBreakdownView.title(.ask))
    }
}
