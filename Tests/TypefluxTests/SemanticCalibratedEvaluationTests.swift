// Nested capture DTOs mirror the frozen JSON fixture schema.
import Foundation
import Testing
@testable import Typeflux

@Suite("Frozen semantic ranking quality", .serialized)
struct SemanticCalibratedEvaluationTests {
    struct Captured: Decodable {
        var documents: [SemanticSearchEvaluationTests.Fixture.Document]
        var queries: [SemanticSearchEvaluationTests.Fixture.Query]
        var vectors: [[Float]]
        // Keep the frozen capture key verbatim.
        // swiftlint:disable:next identifier_name
        var query_vectors: [String: [Float]]
    }

    struct Holdout: Decodable { var queries: [SemanticSearchEvaluationTests.Fixture.Query] }

    @Test func `new wording holdout uses a freshly loaded real model when requested`() throws {
        guard let model = ProcessInfo.processInfo.environment["TYPEFLUX_SEMANTIC_HOLDOUT_MODEL"] else { return }
        let folder = SemanticSearchEvaluationTests.repository
            .appendingPathComponent("docs/validation/gul-383/optimization/ranking-scale")
        let captured = try JSONDecoder().decode(
            Captured.self,
            from: Data(contentsOf: folder.appendingPathComponent("raw-quality-vectors.json"))
        )
        let holdout = try JSONDecoder().decode(
            Holdout.self,
            from: Data(contentsOf: folder.appendingPathComponent("holdout-queries.json"))
        )
        let root = try semanticFixture(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try SemanticFileStore(url: root.appendingPathComponent("index.sqlite"))
        let encoder = SemanticEmbeddingWorker(helper: SemanticModel.helperURL, model: URL(fileURLWithPath: model))
        defer { encoder.stop() }
        for document in captured.documents {
            let vector = try encoder
                .embed(["title: \(document.id).txt | text: " + document.text], cancelled: { false })[0]
            try store.replace(path: root.path + "/" + document.id + ".txt", modified: Date(), bytes: 1,
                              chunks: [.init(text: document.text, page: nil)], vectors: [vector])
        }
        var rows: [[String: Any]] = []
        for query in holdout.queries {
            // Independent request for every ID, including duplicate wording for bilingual labels.
            let vector = try encoder.embed(["task: search result | query: " + query.query], cancelled: { false })[0]
            let hits = try store.search(vector: vector, text: query.query, query: .init(query.query), type: .all,
                                        scope: semanticScope(root.path), limit: 5, cancelled: { false })
            let ids = hits.map { ($0.name as NSString).deletingPathExtension }
            let rank = ids.firstIndex { query.expected.contains($0) }.map { $0 + 1 }
            rows.append(["id": query.id, "group": query.group, "rank": rank as Any? ?? NSNull(), "hits": ids])
        }
        try JSONSerialization.data(withJSONObject: ["rows": rows, "queries": holdout.queries.count,
                                                    "indexed_documents": captured.documents.count,
                                                    "model_sha256": SemanticModel.sha256,
                                                    "scope": """
                                                    New wording holdout; fresh real model embeddings and production store/ranker. Shared source facts. No extraction or UI in this quality harness.
                                                    """] as [
                                       String: Any
                                   ],
                                   options: [.prettyPrinted, .sortedKeys])
            .write(to: folder.appendingPathComponent("production-holdout.json"))
    }
}
