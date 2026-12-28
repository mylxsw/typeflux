import Testing
@testable import Typeflux

@MainActor
@Suite("Prepaid account billing link", .serialized, .exclusiveUIState)
struct PrepaidMembershipRenderingTests {
    @Test func activePrepaidMembershipLinksToPlans() async {
        let fixture = AccountViewRenderingTests.Fixture()
        fixture.subscription = BillingSubscriptionSnapshot(
            planCode: "pro", status: "active", currentPeriodStart: "2026-10-18T00:00:00Z",
            currentPeriodEnd: "2099-01-31T00:00:00Z", cancelAtPeriodEnd: false,
            entitled: true, active: true, paid: true, periodSource: "aidea", billingEnabled: true,
            billingMode: "prepaid", autoRenew: false
        )
        fixture.credits = CloudCreditSummary(limit: 400, used: 83.88, remaining: 316.12, unlimited: false,
                                            addon: CloudAddonCredits(balance: 190, usedThisPeriod: 0, remaining: 190))
        let helper = AccountViewRenderingTests()
        let auth = helper.makeAuth(fixture)
        await auth.refreshSubscription()
        await auth.refreshUsage()
        #expect(AccountStatusPresentation.make(subscription: auth.subscription, credits: fixture.credits,
                                              usagePeriodStart: nil, usagePeriodEnd: nil).billingLink == .plans)
    }
}
