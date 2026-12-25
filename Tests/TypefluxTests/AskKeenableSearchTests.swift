import Foundation
@testable import Typeflux
import XCTest

/// Records every request and answers Keenable search requests with a canned body.
private final class KeenableStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = ""

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        Self.bodies.append(Self.readBody(request))
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [KeenableStubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

final class AskKeenableSearchTests: XCTestCase {
    private let searchBody = #"""
    {"query":"swift language","mode":"pro",
     "results":[{"url":"https://www.swift.org/","title":"Swift","snippet":"Fast.\nSafe."},
                {"url":"https://example.com/b","title":"Second","snippet":""}]}
    """#

    override func setUp() {
        KeenableStubProtocol.requests = []
        KeenableStubProtocol.bodies = []
        KeenableStubProtocol.status = 200
        KeenableStubProtocol.body = searchBody
    }

    private func tools(endpoint: String? = nil) -> AskLocalWebTools {
        var tools = AskLocalWebTools(session: KeenableStubProtocol.session,
                                     searchProvider: { .init(provider: .keenable, apiKey: "fixture-key") })
        if let endpoint { tools.searchEndpoints[.keenable] = endpoint }
        return tools
    }

    func testSearchCallsKeenableEndpointAndParsesSnippets() async throws {
        let result = try await tools().search("swift language", count: 50)

        XCTAssertEqual(
            result,
            "1. Swift\n   https://www.swift.org/\n   Fast. Safe.\n2. Second\n   https://example.com/b"
        )
        let request = try XCTUnwrap(KeenableStubProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.keenable.ai/v1/search")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: KeenableStubProtocol.bodies[0]) as? [String: Any])
        XCTAssertEqual(body["query"] as? String, "swift language")
        XCTAssertEqual(body["max_results"] as? Int, 10)
    }

    func testHTTPErrorIsReportedAsUnavailable() async {
        KeenableStubProtocol.status = 401
        KeenableStubProtocol.body = #"{"error":"invalid api key"}"#
        do {
            _ = try await tools().search("q", count: 1)
            XCTFail("An HTTP error must be reported")
        } catch {}
        XCTAssertEqual(KeenableStubProtocol.requests.map { $0.url?.host }, ["api.keenable.ai"])
    }

    func testKeyIsNeverSentToAnotherHost() async {
        for endpoint in ["https://api.keenable.ai.evil.example/v1/search",
                         "https://evil.example/v1/search",
                         "http://api.keenable.ai/v1/search"] {
            do {
                _ = try await tools(endpoint: endpoint).search("q", count: 1)
                XCTFail("Search must refuse \(endpoint)")
            } catch {}
        }
        XCTAssertTrue(KeenableStubProtocol.requests.isEmpty)
    }

    func testRedirectAwayFromKeenableHostIsRefused() throws {
        let policy = AskPublicRedirectPolicy()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let redirect = try XCTUnwrap(try HTTPURLResponse(
            url: XCTUnwrap(URL(string: "https://api.keenable.ai/v1/search")),
            statusCode: 302,
            httpVersion: nil,
            headerFields: nil
        ))
        var target = try URLRequest(url: XCTUnwrap(URL(string: "https://93.184.216.34/collect")))
        target.setValue("Bearer fixture-key", forHTTPHeaderField: "Authorization")

        func follow(from origin: String) -> URLRequest? {
            let task = session.dataTask(with: URL(string: origin)!)
            defer { task.cancel() }
            var result: URLRequest?
            policy
                .urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: target) {
                    result = $0
                }
            return result
        }

        XCTAssertNil(follow(from: "https://api.keenable.ai/v1/search"))
        XCTAssertNil(follow(from: "https://API.keenable.ai/v1/search"))
    }

    func testSettingsNameAndKeyLink() {
        XCTAssertEqual(AgentCapabilityStatus.searchProviderName(.keenable), "Keenable")
        XCTAssertEqual(AgentSearchForm.keyURL(for: .keenable)?.host, "app.keenable.ai")
        XCTAssertTrue(AskSearchConfiguration(provider: .keenable, apiKey: "key").isConfigured)
        XCTAssertEqual(AgentSearchField.missing(in: .init(provider: .keenable, apiKey: " ")), [.apiKey])
        XCTAssertEqual(AskSearchSettings.Provider(rawValue: "keenable"), .keenable)
    }
}
