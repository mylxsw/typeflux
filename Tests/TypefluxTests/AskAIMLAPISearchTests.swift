import Foundation
@testable import Typeflux
import XCTest

/// Records every request and answers AI/ML API tool runs with a canned body.
private final class AIMLAPIStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []
    nonisolated(unsafe) static var status = 201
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
        configuration.protocolClasses = [AIMLAPIStubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

final class AskAIMLAPISearchTests: XCTestCase {
    private let runBody = #"""
    {"id":"run","tool":"web/search","status":"completed","is_error":false,
     "output":{"results":[{"url":"https://www.swift.org/","title":"Swift","snippet":"Fast.\nSafe."},
                          {"url":"https://example.com/b","title":"Second","snippet":""}]}}
    """#

    override func setUp() {
        AIMLAPIStubProtocol.requests = []
        AIMLAPIStubProtocol.bodies = []
        AIMLAPIStubProtocol.status = 201
        AIMLAPIStubProtocol.body = runBody
    }

    private func tools(endpoint: String? = nil) -> AskLocalWebTools {
        var tools = AskLocalWebTools(session: AIMLAPIStubProtocol.session,
                                     searchProvider: { .init(provider: .aimlAPI, apiKey: "fixture-key") })
        if let endpoint { tools.searchEndpoints[.aimlAPI] = endpoint }
        return tools
    }

    func testSearchRunsWebSearchToolOnAIMLAPIHost() async throws {
        let result = try await tools().search("swift language", count: 50)

        XCTAssertEqual(
            result,
            "1. Swift\n   https://www.swift.org/\n   Fast. Safe.\n2. Second\n   https://example.com/b"
        )
        let request = try XCTUnwrap(AIMLAPIStubProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://tools.aimlapi.com/v1/tools/run")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: AIMLAPIStubProtocol.bodies[0]) as? [String: Any])
        XCTAssertEqual(body["tool"] as? String, "web/search")
        let input = try XCTUnwrap(body["input"] as? [String: Any])
        XCTAssertEqual(input["query"] as? String, "swift language")
        XCTAssertEqual(input["max_results"] as? Int, 10)
    }

    func testFailedRunIsReportedAsUnavailable() async {
        AIMLAPIStubProtocol.body = #"{"is_error":true,"output":{"results":[]}}"#
        do {
            _ = try await tools().search("q", count: 1)
            XCTFail("A failed tool run must not look like an empty result")
        } catch {}

        AIMLAPIStubProtocol.status = 401
        AIMLAPIStubProtocol.body = #"{"error":{"message":"bad key"}}"#
        do {
            _ = try await tools().search("q", count: 1)
            XCTFail("An HTTP error must be reported")
        } catch {}
        XCTAssertEqual(AIMLAPIStubProtocol.requests.map { $0.url?.host }, ["tools.aimlapi.com", "tools.aimlapi.com"])
    }

    func testKeyIsNeverSentToAnotherHost() async {
        for endpoint in ["https://tools.aimlapi.com.evil.example/v1/tools/run",
                         "https://api.aimlapi.com/v1/tools/run",
                         "https://evil.example/v1/tools/run",
                         "http://tools.aimlapi.com/v1/tools/run"] {
            do {
                _ = try await tools(endpoint: endpoint).search("q", count: 1)
                XCTFail("Search must refuse \(endpoint)")
            } catch {}
        }
        XCTAssertTrue(AIMLAPIStubProtocol.requests.isEmpty)
    }

    func testRedirectAwayFromAIMLAPIHostIsRefused() throws {
        let policy = AskPublicRedirectPolicy()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let redirect = try XCTUnwrap(try HTTPURLResponse(
            url: XCTUnwrap(URL(string: "https://tools.aimlapi.com/v1/tools/run")),
            statusCode: 302,
            httpVersion: nil,
            headerFields: nil
        ))
        // A numeric public address passes the existing public-address check without DNS.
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

        XCTAssertNil(follow(from: "https://tools.aimlapi.com/v1/tools/run"))
        XCTAssertNil(follow(from: "https://TOOLS.aimlapi.com/v1/tools/run"))
        // Other search providers keep the existing public-redirect behavior.
        XCTAssertNotNil(follow(from: "https://api.tavily.com/search"))
    }

    func testSettingsNameAndKeyLink() {
        XCTAssertEqual(AgentCapabilityStatus.searchProviderName(.aimlAPI), "AI/ML API")
        XCTAssertEqual(AgentSearchForm.keyURL(for: .aimlAPI)?.host, "aimlapi.com")
        XCTAssertTrue(AskSearchConfiguration(provider: .aimlAPI, apiKey: "key").isConfigured)
        XCTAssertEqual(AgentSearchField.missing(in: .init(provider: .aimlAPI, apiKey: " ")), [.apiKey])
        XCTAssertEqual(AskSearchSettings.Provider(rawValue: "aimlAPI"), .aimlAPI)
    }
}
