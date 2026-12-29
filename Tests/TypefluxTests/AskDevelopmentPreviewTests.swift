import Network
@testable import Typeflux
import XCTest

@MainActor final class AskDevelopmentPreviewTests: XCTestCase {
    typealias Fixture = AskProjectLoopTests.Fixture

    func testActualLeaseOriginScopeAndStopAreRequired() async throws {
        let fixture = try Fixture(); defer { fixture.close() }
        let lease = try await fixture.start("serve.py", service: true)
        _ = try await fixture.runtime.wait(lease, ready: true)
        let preview = try fixture.tools.terminalPreview(
            lease.reference,
            entry: "index.html",
            resources: ["index.html", "app.js", "style.css"]
        )
        defer { preview.close() }
        let otherLease = try await fixture.start("serve.py", service: true)
        _ = try await fixture.runtime.wait(otherLease, ready: true)
        fixture.tools.cancelProjectRun(.init(ownerId: "owner", conversationId: "conversation", runId: "old-run"))
        XCTAssertEqual(try fixture.runtime.runtime.status(otherLease, scope: fixture.runtime.scope).state, .ready)
        XCTAssertThrowsError(try preview.validate(process: otherLease.reference))
        XCTAssertThrowsError(try preview.validate(address: fixture.runtime.runtime.serviceAddress(otherLease, scope: fixture.runtime.scope)))
        for property in ["id", "instance", "owner", "conversation", "run", "workspace"] {
            var forged = lease.reference
            switch property {
            case "id": forged.id = "other"
            case "instance": forged.instanceId = "previous-session"
            case "owner": forged.ownerId = "other"
            case "conversation": forged.conversationId = "other"
            case "run": forged.runId = "other"
            default: forged.workspaceId = "other"
            }
            XCTAssertThrowsError(try preview.validate(process: forged))
            XCTAssertThrowsError(try fixture.tools.terminalStatus(forged))
        }
        XCTAssertThrowsError(try preview.validate(address: URL(string: "http://localhost:\(lease.port!)")))
        for resources in [["../escape"], ["index.html", "index.html"], ["index.html?q=1"], []] {
            XCTAssertThrowsError(try fixture.tools.terminalPreview(
                lease.reference,
                entry: "index.html",
                resources: resources
            ))
        }
        do { _ = try await preview.load("../escape"); XCTFail("Expected rejection") } catch {}
        let data = try await preview.load("index.html")
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("Prototype"))
        try fixture.tools.stopTerminal(lease.reference)
        XCTAssertThrowsError(try preview.validate())
        do { _ = try await preview.load("index.html"); XCTFail("Expected rejection") } catch {}
    }

    func testRevocationRunReplacementTimeoutAndShutdownInvalidatePages() async throws {
        for action in ["revoke", "replace", "timeout", "shutdown", "workspace"] {
            let fixture = try Fixture(); defer { fixture.close() }
            let lease = try await fixture.start("serve.py", service: true, timeout: action == "timeout" ? 1.5 : 10)
            _ = try await fixture.runtime.wait(lease, ready: true)
            let preview = try fixture.tools.terminalPreview(
                lease.reference,
                entry: "index.html",
                resources: ["index.html"]
            )
            defer { preview.close() }
            var invalidated = false; preview.invalidated = { invalidated = true }
            switch action {
            case "revoke": fixture.settings.askFileAccessFolders = []; fixture.runtime.runtime.reconcileAuthorization()
            case "replace": fixture.tools.bindExecution(
                    ownerId: "owner",
                    conversationId: "conversation",
                    runId: "new-run"
                )
            case "timeout": _ = try await fixture.runtime.wait(lease); fixture.runtime.runtime.reconcileAuthorization()
            case "workspace": fixture.runtime.runtime.workspaceDeleted(lease.workspace, scope: fixture.runtime.scope)
            default: fixture.runtime.runtime.shutdown()
            }
            XCTAssertTrue(invalidated, action); XCTAssertThrowsError(try preview.validate())
        }
    }

    func testProxyDeniesRedirectOversizedMissingAndCancelledResponses() async throws {
        for kind in ["redirect", "length", "stream", "missing", "cancel"] {
            let fixture = try Fixture(); defer { fixture.close() }
            let scriptURL = fixture.runtime.source.appendingPathComponent("serve.py")
            var script = try String(contentsOf: scriptURL)
            if kind == "redirect" {
                script = script.replacingOccurrences(of: "body = Path(resources[path]).read_bytes()", with:
                    "client.sendall(b'HTTP/1.1 302 Found\\r\\nLocation: http://127.0.0.1:1/leak\\r\\nContent-Length: 0\\r\\n\\r\\n'); continue")
            } else if kind == "stream" {
                script = script.replacingOccurrences(of: "body = Path(resources[path]).read_bytes()", with:
                    "client.sendall(b'HTTP/1.1 200 OK\\r\\nConnection: close\\r\\n\\r\\n' + b'x'*512); continue")
            }
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            let lease = try await fixture.start("serve.py", service: true)
            _ = try await fixture.runtime.wait(lease, ready: true)
            let preview = try AskDevelopmentPreview(
                runtime: fixture.runtime.runtime,
                lease: lease,
                scope: fixture.runtime.scope,
                entry: "index.html",
                paths: ["index.html", "missing.html"],
                maximumFileBytes: kind == "length" || kind == "stream" ? 64 : 16384
            )
            defer { preview.close() }
            if kind == "cancel" {
                preview.close()
            }
            do { _ = try await preview.load(kind == "missing" ? "missing.html" : "index.html"); XCTFail(kind) } catch {}
        }
    }
}
