@testable import Typeflux
import XCTest

@MainActor
final class ScreenshotFollowUpEditorTests: XCTestCase {
    func testFollowUpNamesAreLocalized() {
        for followUp in ScreenshotFollowUp.allCases {
            XCTAssertFalse(followUp.symbol.isEmpty)
            XCTAssertNotEqual(followUp.title, "screenshot.followUp.\(followUp.rawValue)")
        }
    }
}
