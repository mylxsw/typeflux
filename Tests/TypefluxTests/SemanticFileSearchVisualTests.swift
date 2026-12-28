import Foundation
import Testing
@testable import Typeflux

@Suite
struct SemanticFileSearchVisualTests {
    @Test func diagnosticsEncodeCodesAndCountsWithoutDocumentData() throws {
        let diagnostics = SemanticIndexDiagnostics(id: "diagnostic-fixture", reason: .filesystem, stage: .encoding,
                                                   started: Date(timeIntervalSince1970: 100),
                                                   configurationGeneration: "opaque-generation",
                                                   modelGeneration: "pinned-model",
                                                   extractionGeneration: "recipe-v4", applicationVersion: "test",
                                                   counters: [
                                                       "metadataReused": 19,
                                                       "vectorsInferred": 1
                                                   ])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(diagnostics)
        let text = try #require(String(data: encoded, encoding: .utf8))
        #expect(text.contains("opaque-generation") && text.contains("metadataReused"))
        #expect(!text.contains("/Users/") && !text.contains(".txt"))
    }
}
