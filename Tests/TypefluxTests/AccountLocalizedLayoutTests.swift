import Foundation
import Testing
@testable import Typeflux

@MainActor
@Suite("Account localized layout", .serialized, .exclusiveUIState)
struct AccountLocalizedLayoutTests {
    private static let languages: [AppLanguage] = [.english, .japanese, .korean, .traditionalChinese,
                                                   .simplifiedChinese]

    static func prepaid(end: String = "2027-02-01T00:00:00Z") -> BillingSubscriptionSnapshot {
        BillingSubscriptionSnapshot(
            planCode: "pro", status: "active", currentPeriodStart: AccountViewRenderingTests.start,
            currentPeriodEnd: end, cancelAtPeriodEnd: false, entitled: true, active: true, paid: true,
            periodSource: "aidea", billingEnabled: true, billingMode: "prepaid", autoRenew: false
        )
    }

    // MARK: - Prepaid expiry

    @Test func prepaidMembershipShowsItsExpiryUnderThePlan() throws {
        let status = AccountStatusPresentation.make(subscription: Self.prepaid(), credits: nil,
                                                    usagePeriodStart: nil, usagePeriodEnd: nil)
        let end = try #require(ISO8601DateFormatter.typefluxBillingDate(from: "2027-02-01T00:00:00Z"))
        #expect(status.heroPeriodNote(isPrepaidMembership: true) == .ends(end))
    }

    @Test func cancelledSubscriptionLeavesItsEndDateToTheRestoreOffer() throws {
        let cancelled = AccountViewRenderingTests.snapshot(plan: "pro", status: "active", paid: true, cancel: true)
        let status = AccountStatusPresentation.make(subscription: cancelled, credits: nil,
                                                    usagePeriodStart: nil, usagePeriodEnd: nil)
        #expect(status.periodNote != nil)
        #expect(status.heroPeriodNote(isPrepaidMembership: false) == nil)
        guard case .restore = status.offer else {
            Issue.record("A cancelled subscription offers to restore")
            return
        }
    }

    @Test func otherNotesAreUnchanged() throws {
        let renewing = AccountViewRenderingTests.snapshot(plan: "pro", status: "active", paid: true)
        let status = AccountStatusPresentation.make(subscription: renewing, credits: nil,
                                                    usagePeriodStart: nil, usagePeriodEnd: nil)
        #expect(status.heroPeriodNote(isPrepaidMembership: false) == status.periodNote)
        guard case .renews = status.periodNote else {
            Issue.record("An active subscription renews")
            return
        }
        let free = AccountViewRenderingTests.snapshot(plan: "free", status: "free", paid: false)
        let freeStatus = AccountStatusPresentation.make(subscription: free, credits: nil,
                                                        usagePeriodStart: nil, usagePeriodEnd: AccountViewRenderingTests.end)
        #expect(freeStatus.heroPeriodNote(isPrepaidMembership: false) == freeStatus.periodNote)
    }

    @Test func prepaidExpiryTextIsLocalized() throws {
        let previous = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(previous) }
        let end = try #require(ISO8601DateFormatter.typefluxBillingDate(from: "2027-02-01T00:00:00Z"))
        AppLocalization.shared.setLanguage(.english)
        let english = AccountStatusText.period(.ends(end), locale: AppLocalization.shared.locale)
        for language in Self.languages where language != .english {
            AppLocalization.shared.setLanguage(language)
            let text = AccountStatusText.period(.ends(end), locale: AppLocalization.shared.locale)
            #expect(!text.contains("account.status"), "\(language)")
            #expect(text != english, "\(language)")
        }
    }
}
