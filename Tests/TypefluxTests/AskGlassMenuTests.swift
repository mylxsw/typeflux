import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask glass menu", .serialized, .exclusiveUIState)
@MainActor
struct AskGlassMenuTests {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func footerOnlyOffersMakingANewDefault() {
        #expect(AskModelChoices.offersMakeDefault(showsDefaultAction: true, selectionAvailable: true,
                                                  reference: "cloud:a", defaultReference: "cloud:b"))
        #expect(!AskModelChoices.offersMakeDefault(showsDefaultAction: true, selectionAvailable: true,
                                                   reference: "cloud:a", defaultReference: "cloud:a"))
        #expect(!AskModelChoices.offersMakeDefault(showsDefaultAction: true, selectionAvailable: false,
                                                   reference: "cloud:a", defaultReference: "cloud:b"))
        #expect(!AskModelChoices.offersMakeDefault(showsDefaultAction: false, selectionAvailable: true,
                                                   reference: "cloud:a", defaultReference: "cloud:b"))
    }
}
