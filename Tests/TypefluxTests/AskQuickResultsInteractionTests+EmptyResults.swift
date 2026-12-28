import AppKit
import Foundation
import Testing
@testable import Typeflux

/// The results area offers something whenever it would be empty: starters for a
/// question with context, and Ask AI first when a search finds nothing.
extension AskQuickResultsInteractionTests {

    private static let report = AskAttachment(kind: .file, name: "Report.pdf", byteSize: 2048,
                                              text: "Revenue grew 12%.", pages: 2)
}
