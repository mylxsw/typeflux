import Network
@testable import Typeflux
import WebKit
import XCTest

@MainActor final class AskPreviewHostTests: XCTestCase {
    func bundle(html: String) -> AskArtifactBundle {
        let data = Data(html.utf8)
        let ref = AskArtifactRef(id: UUID().uuidString.lowercased(), ownerId: "o", conversationId: "c", runId: "r",
                                 version: "1", mediaType: "text/html", sizeBytes: Int64(data.count),
                                 sha256: AskToolPolicy.digest(data), cleanup: "device_30_days")
        return .init(manifest: .init(ref: ref, createdAt: Date(), entry: "index.html", resources: []),
                     files: ["index.html": data, "app.js": Data("globalThis.localScript = 42".utf8),
                             "style.css": Data("body { color: rgb(1, 2, 3); }".utf8)])
    }

    func testPolicyRejectsCrossArtifactTraversalAndFileURLs() throws {
        let policy = AskPreviewPolicy(token: "test", paths: ["index.html", "a b.txt"])
        XCTAssertEqual(try policy.path(policy.url("a b.txt")), "a b.txt")
        XCTAssertEqual(try policy.path(XCTUnwrap(URL(string: "typeflux-artifact://test/index.html?v=2"))), "index.html")
        XCTAssertEqual(
            try policy.path(XCTUnwrap(URL(string: "typeflux-artifact://test/index.html#section"))),
            "index.html"
        )
        for value in ["file:///etc/passwd", "https://example.com/index.html", "typeflux-artifact://other/index.html",
                      "typeflux-artifact://test/../outside", "typeflux-artifact://test/%2e%2e/outside",
                      "typeflux-artifact://test/%252e%252e/outside", "typeflux-artifact://test/missing",
                      "typeflux-artifact://user@test/index.html", "typeflux-artifact://test:80/index.html",
                      "typeflux-artifact://test/a%5cb"] {
            XCTAssertThrowsError(try policy.path(XCTUnwrap(URL(string: value))), value)
        }
        XCTAssertTrue(policy.contentSecurityPolicy.contains("sandbox allow-scripts;"))
        XCTAssertFalse(policy.contentSecurityPolicy.contains("allow-same-origin"))
    }

    func testRolloutAndDynamicSourceFailClosed() async throws {
        let host = AskPreviewHost()
        let data = bundle(html: "hi")
        do { _ = try await host.open(.artifact(data.manifest.ref), enabled: false) { _ in data }; XCTFail() }
        catch { XCTAssertEqual(error as? AskArtifactError, .previewDisabled) }
        let process = AskProcessRef(id: "p", ownerId: "o", conversationId: "c", runId: "r", workspaceId: "w",
                                    instanceId: "i", startedAt: Date(), cleanup: "app_session")
        do {
            _ = try await host.open(
                .developmentService(process: process, address: XCTUnwrap(URL(string: "http://127.0.0.1:9000"))),
                enabled: true
            ) { _ in data }
            XCTFail()
        } catch { XCTAssertEqual(error as? AskArtifactError, .dynamicUnavailable) }
        var ref = data.manifest.ref; ref.mediaType = "application/octet-stream"
        do { _ = try await host.open(.artifact(ref), enabled: true) { _ in data }; XCTFail() }
        catch { XCTAssertEqual(error as? AskArtifactError, .unsupported) }
    }

    func testCloseAndRevocationDuringRuleCompilationDoNotPublishAView() async throws {
        let host = AskPreviewHost(), data = bundle(html: "<h1>unpublished</h1>")
        let cancelled = Task { @MainActor in
            try await host.open(.artifact(data.manifest.ref), enabled: true) { _ in data }
        }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertNil(host.webView)
        do {
            _ = try await host.open(.artifact(data.manifest.ref), enabled: true) { _ in
                host.close()
                return data
            }
            XCTFail("Closed preview must not resume loading")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertNil(host.webView)
        var loads = 0
        do {
            _ = try await host.open(.artifact(data.manifest.ref), enabled: true) { _ in
                loads += 1
                if loads > 1 {
                    throw AskArtifactError.denied
                }
                return data
            }
            XCTFail("Revoked preview must not begin loading")
        } catch { XCTAssertEqual(error as? AskArtifactError, .denied) }
        XCTAssertNil(host.webView)
    }
}
