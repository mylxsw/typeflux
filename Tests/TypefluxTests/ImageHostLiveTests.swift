import AppKit
@testable import Typeflux
import XCTest

/// Uploads to a real S3-compatible service. Skipped unless `TYPEFLUX_S3_E2E_ENDPOINT`,
/// `TYPEFLUX_S3_E2E_BUCKET`, `TYPEFLUX_S3_E2E_ACCESS_KEY` and `TYPEFLUX_S3_E2E_SECRET` are set; the bucket
/// must allow anonymous reads. `TYPEFLUX_S3_E2E_PRIVATE_BUCKET` adds the private bucket checks.
@MainActor
final class ImageHostLiveTests: XCTestCase {
    private struct Config {
        var endpoint: String
        var bucket: String
        var accessKey: String
        var secret: String
        var privateBucket: String?
    }

    private func config() throws -> Config {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["TYPEFLUX_S3_E2E_ENDPOINT"], let bucket = env["TYPEFLUX_S3_E2E_BUCKET"],
              let accessKey = env["TYPEFLUX_S3_E2E_ACCESS_KEY"], let secret = env["TYPEFLUX_S3_E2E_SECRET"]
        else { throw XCTSkip("No live S3 endpoint configured") }
        return Config(endpoint: endpoint, bucket: bucket, accessKey: accessKey, secret: secret,
                      privateBucket: env["TYPEFLUX_S3_E2E_PRIVATE_BUCKET"])
    }

    private func host(_ config: Config, bucket: String? = nil, linkKind: ImageHost.LinkKind = .public) -> ImageHost {
        ImageHost(name: "Live S3", provider: .minio, endpoint: config.endpoint, bucket: bucket ?? config.bucket,
                  accessKeyID: config.accessKey, linkKind: linkKind)
    }

    /// A screenshot-sized PNG with enough detail that it does not compress to nothing.
    private static func screenshot(width: Int = 2880, height: Int = 1800) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var generator = SystemRandomNumberGenerator()
        for row in stride(from: 0, to: height, by: 24) {
            for column in stride(from: 0, to: width, by: 48) {
                context.setFillColor(CGColor(red: .random(in: 0 ... 1, using: &generator),
                                             green: .random(in: 0 ... 1, using: &generator),
                                             blue: .random(in: 0 ... 1, using: &generator), alpha: 1))
                context.fill(CGRect(x: column, y: row, width: 46, height: 22))
            }
        }
        return try! ScreenshotImageExporter.png(context.makeImage()!, scale: 2)
    }

    private func fetch(_ url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func testConnectionTestAgainstARealService() async throws {
        let config = try config()
        let client = ImageHostClient.live
        let credentials = S3Credentials(accessKeyID: config.accessKey, secretAccessKey: config.secret)
        let elapsed = try await client.testConnection(host(config), credentials: credentials)
        print("[E2E] connection test round trip: \(Int(elapsed * 1000)) ms")

        do {
            _ = try await client.testConnection(host(config), credentials: S3Credentials(
                accessKeyID: config.accessKey, secretAccessKey: "wrong-\(config.secret)"
            ))
            XCTFail("a wrong secret must fail")
        } catch let error as ImageHostError {
            XCTAssertEqual(error, .invalidCredentials)
            print("[E2E] wrong secret -> \(error.message)")
        }

        do {
            _ = try await client.testConnection(host(config, bucket: "typeflux-missing-bucket"),
                                                credentials: credentials)
            XCTFail("a missing bucket must fail")
        } catch let error as ImageHostError {
            // S3 answers NoSuchBucket; servers that create buckets on write fail the read-back instead.
            switch error {
            case .noSuchBucket, .notPublic: break
            default: XCTFail("\(error)")
            }
            print("[E2E] missing bucket -> \(error.message)")
        }

        if let privateBucket = config.privateBucket {
            do {
                _ = try await client.testConnection(host(config, bucket: privateBucket), credentials: credentials)
                XCTFail("a private bucket with public links must fail")
            } catch let error as ImageHostError {
                guard case .notPublic = error else { return XCTFail("\(error)") }
                print("[E2E] private bucket, public link -> \(error.message)")
            }
            let presigned = try await client.testConnection(host(config, bucket: privateBucket, linkKind: .presigned),
                                                            credentials: credentials)
            print("[E2E] private bucket, presigned link: \(Int(presigned * 1000)) ms")
        }
    }

    func testUploadServiceEndToEnd() async throws {
        let config = try config()
        let secrets = InMemoryImageHostSecrets()
        let store = ImageHostSettingsStore(defaults: ImageHostFixtures.defaults(), secrets: secrets)
        var hosts = [host(config)]
        if let privateBucket = config.privateBucket {
            hosts.append(host(config, bucket: privateBucket, linkKind: .presigned))
        }
        store.update { settings in hosts.forEach { settings.save($0) } }
        hosts.forEach { secrets.setSecret(config.secret, for: $0.id) }
        var copied: [String] = []
        var recorded: [ClipboardUpload] = []
        let service = ImageHostUploadService(settings: store, client: .live, writeLink: { copied.append($0) },
                                             recordClipboard: { _, upload in recorded.append(upload) },
                                             saveLocally: { _, _ in URL(fileURLWithPath: "/dev/null") })
        let png = Self.screenshot()
        var totals: [Double] = []
        var uploads: [Double] = []
        for run in 0 ..< 10 {
            let id = service.upload(png, pixelWidth: 2880, pixelHeight: 1800, to: hosts[0].id)
            for _ in 0 ..< 3000 where !(service.jobs.first { $0.id == id }?.isFinished ?? true) {
                try await Task.sleep(for: .milliseconds(2))
            }
            let job = try XCTUnwrap(service.jobs.first { $0.id == id })
            guard case let .succeeded(link, _) = job.state else { return XCTFail("run \(run): \(job.state)") }
            let (body, status) = try await fetch(try XCTUnwrap(URL(string: link)))
            XCTAssertEqual(status, 200)
            XCTAssertEqual(body, png, "the link serves exactly the uploaded bytes")
            totals.append(job.timing.total * 1000)
            uploads.append(job.timing.upload * 1000)
            service.dismiss(id)
        }
        XCTAssertEqual(copied.count, 10)
        XCTAssertEqual(recorded.count, 10)
        XCTAssertTrue(copied.allSatisfy { $0.hasPrefix("![](\(config.endpoint)/\(config.bucket)/screenshots/") })
        let sortedTotals = totals.sorted(), sortedUploads = uploads.sorted()
        print("[E2E] \(png.count) byte PNG (2880×1800), 10 uploads: total p50 \(Int(sortedTotals[4])) ms, "
            + "p95 \(Int(sortedTotals[9])) ms; PUT p50 \(Int(sortedUploads[4])) ms")

        XCTAssertEqual(service.hostSettings.copyFormat, .markdown)
        if hosts.count > 1 {
            let id = service.upload(png, pixelWidth: 2880, pixelHeight: 1800, to: hosts[1].id)
            for _ in 0 ..< 3000 where !(service.jobs.first { $0.id == id }?.isFinished ?? true) {
                try await Task.sleep(for: .milliseconds(2))
            }
            guard case let .succeeded(link, expiresAt) = service.jobs.first(where: { $0.id == id })?.state
            else { return XCTFail("presigned upload failed") }
            XCTAssertNotNil(expiresAt)
            XCTAssertTrue(link.contains("X-Amz-Signature="))
            let (body, status) = try await fetch(try XCTUnwrap(URL(string: link)))
            XCTAssertEqual(status, 200)
            XCTAssertEqual(body, png)
            let stripped = try XCTUnwrap(link.components(separatedBy: "?").first.flatMap(URL.init(string:)))
            let (_, anonymous) = try await fetch(stripped)
            XCTAssertEqual(anonymous, 403, "the private object is not readable without the signature")
            print("[E2E] presigned link served 200, unsigned URL \(anonymous)")
        }
    }
}
