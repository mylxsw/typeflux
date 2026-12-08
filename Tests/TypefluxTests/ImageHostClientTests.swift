@testable import Typeflux
import XCTest

final class ImageHostClientTests: XCTestCase {
    private let credentials = S3Credentials(accessKeyID: "minioadmin", secretAccessKey: "minio-secret")
    private let date = Date(timeIntervalSince1970: 1_796_725_263)

    private func client(_ transport: FakeImageHostTransport) -> ImageHostClient {
        let date = date
        return ImageHostClient(transport: transport, now: { date })
    }

    func testUploadSignsAPutWithContentTypeCacheAndACL() async throws {
        let transport = FakeImageHostTransport()
        var host = ImageHostFixtures.minio()
        host.setsPublicReadACL = true
        let link = try await client(transport).upload(ImageHostFixtures.png, key: "a/b.png", contentType: "image/png",
                                                      to: host, credentials: credentials)
        XCTAssertEqual(link.absoluteString, "http://127.0.0.1:9000/shots/a/b.png")
        let sent = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(sent.request.httpMethod, "PUT")
        XCTAssertEqual(sent.body, ImageHostFixtures.png)
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Content-Type"), "image/png")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Cache-Control"), ImageHost.defaultCacheControl)
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "x-amz-acl"), "public-read")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "x-amz-content-sha256"),
                       AskTranslationSigning.sha256Hex(ImageHostFixtures.png))
        let authorization = try XCTUnwrap(sent.request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(authorization.hasPrefix("AWS4-HMAC-SHA256 Credential=minioadmin/20261208/us-east-1/s3/aws4_request"))
        XCTAssertTrue(authorization.contains("SignedHeaders=cache-control;content-type;host;x-amz-acl;x-amz-content-sha256;x-amz-date"))
        XCTAssertFalse(authorization.contains("minio-secret"))
    }

    func testPresignedHostsSkipTheACLAndEmptyCacheControl() async throws {
        let transport = FakeImageHostTransport()
        var host = ImageHostFixtures.minio(linkKind: .presigned)
        host.setsPublicReadACL = true
        host.cacheControl = " "
        let link = try await client(transport).upload(Data([1]), key: "k.png", contentType: "image/png", to: host,
                                                      credentials: credentials)
        XCTAssertTrue(link.absoluteString.contains("X-Amz-Signature="))
        let request = try XCTUnwrap(transport.requests.first?.request)
        XCTAssertNil(request.value(forHTTPHeaderField: "x-amz-acl"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cache-Control"))
    }

    func testUploadFailuresAreTranslated() async {
        let transport = FakeImageHostTransport { _ in
            (403, Data("<Error><Code>SignatureDoesNotMatch</Code></Error>".utf8))
        }
        do {
            _ = try await client(transport).upload(Data([1]), key: "k", contentType: "image/png",
                                                   to: ImageHostFixtures.minio(), credentials: credentials)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? ImageHostError, .invalidCredentials)
        }
        let offline = FakeImageHostTransport { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await client(offline).upload(Data([1]), key: "k", contentType: "image/png",
                                                 to: ImageHostFixtures.minio(), credentials: credentials)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? ImageHostError, .offline)
        }
    }

    func testConnectionTestPutsReadsAndDeletes() async throws {
        let transport = FakeImageHostTransport()
        let time = try await client(transport).testConnection(ImageHostFixtures.minio(), credentials: credentials)
        XCTAssertGreaterThanOrEqual(time, 0)
        let methods = transport.requests.map(\.request.httpMethod)
        XCTAssertEqual(methods, ["PUT", "GET", "DELETE"])
        let key = try XCTUnwrap(transport.requests.first?.request.url?.path)
        XCTAssertTrue(key.hasPrefix("/shots/typeflux-connection-test/"))
        XCTAssertEqual(transport.requests[2].request.url?.path, key)
        XCTAssertEqual(transport.requests[2].request.value(forHTTPHeaderField: "x-amz-content-sha256"),
                       S3Signer.emptyPayloadHash)
        XCTAssertNil(transport.requests[1].request.value(forHTTPHeaderField: "Authorization"))
    }

    func testConnectionTestReportsAPrivateBucketAndStillCleansUp() async {
        let transport = FakeImageHostTransport { request in
            (request.httpMethod == "GET" ? 403 : 200, Data())
        }
        do {
            try await client(transport).testConnection(ImageHostFixtures.minio(), credentials: credentials)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? ImageHostError, .notPublic(status: 403))
        }
        XCTAssertEqual(transport.requests.map(\.request.httpMethod), ["PUT", "GET", "DELETE"])
    }

    func testConnectionTestStopsWhenTheUploadFails() async {
        let transport = FakeImageHostTransport { _ in (404, Data("<Code>NoSuchBucket</Code>".utf8)) }
        do {
            try await client(transport).testConnection(ImageHostFixtures.minio(), credentials: credentials)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? ImageHostError, .noSuchBucket)
        }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testCancelledUploadsReportCancelled() async {
        let transport = FakeImageHostTransport()
        transport.delay = .seconds(5)
        let client = client(transport)
        let task = Task {
            try await client.upload(Data([1]), key: "k", contentType: "image/png", to: ImageHostFixtures.minio(),
                                    credentials: self.credentials)
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertEqual(error as? ImageHostError, .cancelled)
        }
    }

    func testTestImageIsAValidPNG() {
        XCTAssertEqual(PNGPixelSize(ImageHostClient.testImage)?.width, 1)
    }
}
