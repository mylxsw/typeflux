import Foundation
import Testing
@testable import Typeflux

@MainActor
@Suite("Account view behavior", .serialized, .exclusiveUIState)
struct AccountViewRenderingTests {
    final class Fixture {
        var subscription = BillingSubscriptionSnapshot.none
        var credits: CloudCreditSummary?
    }

    static let start = "2026-10-01T00:00:00Z"
    static let end = "2026-11-01T00:00:00Z"

    static func snapshot(plan: String, status: String, paid: Bool, cancel: Bool = false,
                         billing: Bool = true) -> BillingSubscriptionSnapshot {
        BillingSubscriptionSnapshot(planCode: plan, status: status, currentPeriodStart: start, currentPeriodEnd: end,
                                    cancelAtPeriodEnd: cancel, entitled: status == "active" || status == "free",
                                    paid: paid, billingEnabled: billing)
    }

    /// `signedIn: false` builds a session-less state rather than calling
    /// `logout()`, whose app-wide notification would reset the Ask models of
    /// suites running in parallel.
    func makeAuth(_ fixture: Fixture, signedIn: Bool = true) -> AuthState {
        AuthState(
            loadStoredToken: { signedIn ? ("valid-token", Int(Date().timeIntervalSince1970) + 3600) : nil },
            loadStoredRefreshToken: { nil },
            loadStoredUserProfile: {
                signedIn ? UserProfile(id: "u", email: "demir@example.com", name: "Demir Von", status: 1,
                                       provider: "password", createdAt: "2026-03-01T00:00:00Z",
                                       updatedAt: "2026-03-01T00:00:00Z") : nil
            },
            saveStoredToken: { _, _ in }, saveStoredUserProfile: { _ in }, clearStoredSession: {},
            fetchProfile: { _ in throw AuthError.invalidResponse },
            fetchSubscription: { _ in fixture.subscription },
            fetchCurrentPeriodUsageStats: { _ in
                CloudUsageCurrentPeriodStats(periodStart: Self.start, periodEnd: Self.end, stats: CloudUsageStats(
                    asrCount: 12, asrAudioDurationMs: 90000, asrOutputChars: 800, chatCount: 3, chatOutputChars: 200,
                    chatInputTokens: 100, chatOutputTokens: 50, chatTotalTokens: 150
                ), credits: fixture.credits)
            }
        )
    }

    @Test func accountFixtureWithoutASessionIsSignedOut() {
        #expect(!makeAuth(Fixture(), signedIn: false).isLoggedIn)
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
