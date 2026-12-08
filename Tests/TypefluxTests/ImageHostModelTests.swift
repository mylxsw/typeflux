@testable import Typeflux
import XCTest

final class ImageHostModelTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    /// 2026-12-08 10:21:03 UTC.
    private let date = Date(timeIntervalSince1970: 1_796_725_263)

    // MARK: Path template

    func testPathTemplateExpandsEveryVariable() {
        let key = ImageHostPathTemplate.key("{yyyy}/{MM}/{dd}/{time}-{timestamp}-{random}-{filename}.{ext}",
                                            date: date, ext: "png", filename: "Shot 1/x", random: "abc123",
                                            timeZone: utc)
        XCTAssertEqual(key, "2026/12/08/102103-1796725263-abc123-Shot-1x.png")
    }

    func testPathTemplateDefaultsAndCleansUp() {
        XCTAssertEqual(ImageHostPathTemplate.key("", date: date, ext: "jpg", filename: "f", random: "r", timeZone: utc),
                       "screenshots/2026/12/r.jpg")
        XCTAssertEqual(ImageHostPathTemplate.key("/a//../b/./{random}", date: date, ext: "png", filename: "f",
                                                 random: "r", timeZone: utc), "a/b/r.png")
        XCTAssertEqual(ImageHostPathTemplate.key("///", date: date, ext: "png", filename: "f", random: "r"), "r.png")
        XCTAssertEqual(ImageHostPathTemplate.sanitized("  "), "--")
        XCTAssertEqual(ImageHostPathTemplate.sanitized("!!"), "screenshot")
    }

    func testRandomTokenIsLowercaseAlphanumeric() {
        let token = ImageHostPathTemplate.randomToken()
        XCTAssertEqual(token.count, 6)
        XCTAssertTrue(token.allSatisfy { $0.isLowercase || $0.isNumber })
        XCTAssertNotEqual(ImageHostPathTemplate.randomToken(length: 12), ImageHostPathTemplate.randomToken(length: 12))
    }

    // MARK: Links

    func testPathStyleAndVirtualHostedObjectURLs() throws {
        let minio = ImageHostFixtures.minio()
        XCTAssertEqual(try minio.objectRequest(method: "PUT", key: "a/b.png").url.absoluteString,
                       "http://127.0.0.1:9000/shots/a/b.png")
        var s3 = ImageHost(name: "", provider: .s3, bucket: "assets", accessKeyID: "k")
        XCTAssertEqual(try s3.objectRequest(method: "GET", key: "x y.png").url.absoluteString,
                       "https://assets.s3.us-east-1.amazonaws.com/x%20y.png")
        s3.endpoint = "assets.s3.us-east-1.amazonaws.com/"
        XCTAssertEqual(try s3.objectRequest(method: "GET", key: "k.png").url.absoluteString,
                       "https://assets.s3.us-east-1.amazonaws.com/k.png")
        s3.endpoint = "https://storage.example.com:8443/base/"
        s3.usesPathStyle = true
        XCTAssertEqual(try s3.objectRequest(method: "GET", key: "k.png").url.absoluteString,
                       "https://storage.example.com:8443/base/assets/k.png")
    }

    func testInvalidEndpointsAndBuckets() {
        var host = ImageHost(name: "", provider: .r2, bucket: "b", accessKeyID: "k")
        XCTAssertThrowsError(try host.resolvedEndpoint()) { XCTAssertEqual($0 as? ImageHostError, .invalidEndpoint) }
        host.endpoint = "ftp://x"
        XCTAssertThrowsError(try host.resolvedEndpoint())
        host.endpoint = ""
        XCTAssertThrowsError(try host.resolvedEndpoint())
        host.endpoint = "https://ok.example.com"
        host.bucket = " "
        XCTAssertThrowsError(try host.objectRequest(method: "PUT", key: "k")) {
            XCTAssertEqual($0 as? ImageHostError, .noSuchBucket)
        }
    }

    func testPublicLinksUseTheCustomDomain() throws {
        let credentials = S3Credentials(accessKeyID: "k", secretAccessKey: "s")
        var host = ImageHostFixtures.minio()
        host.customDomain = "img.example.com/"
        XCTAssertEqual(try host.link(for: "2026/a b.png", credentials: credentials).absoluteString,
                       "https://img.example.com/2026/a%20b.png")
        host.customDomain = "http://cdn.example.com"
        XCTAssertEqual(try host.link(for: "k.png", credentials: credentials).absoluteString,
                       "http://cdn.example.com/k.png")
        host.customDomain = ""
        XCTAssertEqual(try host.link(for: "k.png", credentials: credentials).absoluteString,
                       "http://127.0.0.1:9000/shots/k.png")
        XCTAssertEqual(host.addressSummary, "http://127.0.0.1:9000")
    }

    func testPresignedLinksIgnoreTheCustomDomain() throws {
        var host = ImageHostFixtures.minio(linkKind: .presigned)
        host.customDomain = "img.example.com"
        host.presignExpiry = 3600
        host.region = " "
        let link = try host.link(for: "k.png", credentials: .init(accessKeyID: "k", secretAccessKey: "s"), date: date)
        XCTAssertTrue(link.absoluteString.hasPrefix("http://127.0.0.1:9000/shots/k.png?X-Amz-Algorithm="))
        XCTAssertTrue(link.absoluteString.contains("X-Amz-Expires=3600"))
        XCTAssertTrue(link.absoluteString.contains("%2Fus-east-1%2Fs3%2F"))
        XCTAssertEqual(host.addressSummary, "http://127.0.0.1:9000")
    }

    func testLinkFormats() {
        let url = "https://x.com/a.png"
        XCTAssertEqual(UploadLinkFormat.url.text(for: url), url)
        XCTAssertEqual(UploadLinkFormat.markdown.text(for: url, alt: "a]b"), "![ab](https://x.com/a.png)")
        XCTAssertEqual(UploadLinkFormat.html.text(for: "https://x.com/?a=1&b=\"2\"", alt: "<t>"),
                       "<img src=\"https://x.com/?a=1&amp;b=&quot;2&quot;\" alt=\"&lt;t&gt;\">")
        XCTAssertEqual(UploadLinkFormat.url.next, .markdown)
        XCTAssertEqual(UploadLinkFormat.html.next, .url)
        XCTAssertEqual(UploadImageFormat.jpeg.fileExtension, "jpg")
        XCTAssertEqual(UploadImageFormat.png.contentType, "image/png")
    }

    func testProviderPresetsAndBadges() {
        for provider in ImageHostProvider.allCases {
            XCTAssertFalse(provider.badge.isEmpty)
            XCTAssertFalse(provider.preset.region.isEmpty)
            XCTAssertNotEqual(provider.tint, 0)
        }
        XCTAssertTrue(ImageHostProvider.minio.preset.usesPathStyle)
        XCTAssertTrue(ImageHostProvider.oss.preset.setsPublicReadACL)
        XCTAssertEqual(ImageHostProvider.r2.preset.region, "auto")
        let host = ImageHost(name: "  ", provider: .b2, bucket: "b", accessKeyID: "k")
        XCTAssertEqual(host.displayName, "Backblaze B2")
        XCTAssertEqual(host.summary, "Backblaze B2 · b")
    }

    // MARK: Settings

    func testSettingsKeepADefaultHost() {
        var settings = ImageHostSettings()
        let first = ImageHostFixtures.minio(name: "A")
        let second = ImageHostFixtures.minio(name: "B")
        settings.save(first)
        XCTAssertEqual(settings.defaultHostID, first.id)
        settings.save(second)
        XCTAssertEqual(settings.defaultHost?.id, first.id)
        settings.save(second, makeDefault: true)
        XCTAssertEqual(settings.defaultHost?.id, second.id)
        var renamed = second
        renamed.name = "B2"
        settings.save(renamed)
        XCTAssertEqual(settings.hosts.map(\.name), ["A", "B2"])
        XCTAssertEqual(settings.host(nil)?.id, second.id)
        XCTAssertEqual(settings.host(first.id)?.name, "A")
        XCTAssertNil(settings.host(UUID()))
        settings.remove(second.id)
        XCTAssertEqual(settings.defaultHostID, first.id)
        settings.remove(first.id)
        XCTAssertNil(settings.defaultHostID)
        XCTAssertNil(settings.defaultHost)
    }

    func testRecordingChecksMarksLastUse() {
        let host = ImageHostFixtures.minio()
        var settings = ImageHostSettings(hosts: [host])
        settings.record(.init(succeeded: false, date: date), for: host.id, used: true)
        XCTAssertEqual(settings.hosts[0].lastCheck?.succeeded, false)
        XCTAssertNil(settings.hosts[0].lastUsed)
        settings.record(.init(succeeded: true, date: date), for: host.id, used: true)
        XCTAssertEqual(settings.hosts[0].lastUsed, date)
        settings.record(.init(succeeded: true, date: date), for: UUID(), used: true)
    }

    func testSettingsDecodingToleratesBrokenAndOldData() throws {
        let host = ImageHostFixtures.minio()
        let json = """
        {"hosts":[{"id":"\(host.id.uuidString)","provider":"minio","bucket":"shots"},{"broken":true},
         {"id":"\(UUID().uuidString)","provider":"unknown"}],
         "copyFormat":"rtf","imageFormat":"jpeg","keepsLocalCopy":true}
        """
        let settings = try JSONDecoder().decode(ImageHostSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.hosts.count, 2)
        XCTAssertEqual(settings.hosts[0].endpoint, ImageHostProvider.minio.preset.endpoint)
        XCTAssertEqual(settings.hosts[0].pathTemplate, ImageHost.defaultPathTemplate)
        XCTAssertEqual(settings.hosts[1].provider, .custom)
        XCTAssertEqual(settings.copyFormat, .markdown)
        XCTAssertEqual(settings.imageFormat, .jpeg)
        XCTAssertTrue(settings.keepsLocalCopy)
        let empty = try JSONDecoder().decode(ImageHostSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, ImageHostSettings())
    }

    func testStoreRoundTripsWithoutSecretsInDefaults() throws {
        let defaults = ImageHostFixtures.defaults()
        let secrets = InMemoryImageHostSecrets()
        let store = ImageHostSettingsStore(defaults: defaults, secrets: secrets)
        let host = ImageHostFixtures.minio()
        let changed = expectation(forNotification: ImageHostSettingsStore.didChange, object: store)
        store.update { $0.save(host) }
        store.setSecret("super-secret-value", for: host.id)
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(ImageHostSettingsStore(defaults: defaults, secrets: secrets).settings.hosts, [host])
        let raw = try XCTUnwrap(defaults.data(forKey: ImageHostSettingsStore.defaultsKey))
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("super-secret-value"))
        XCTAssertEqual(store.secret(for: host.id), "super-secret-value")
        store.remove(host.id)
        XCTAssertTrue(store.settings.hosts.isEmpty)
        XCTAssertNil(store.secret(for: host.id))
        defaults.set(Data("garbage".utf8), forKey: ImageHostSettingsStore.defaultsKey)
        XCTAssertEqual(store.settings, ImageHostSettings())
    }

    func testKeychainSecretStoreUsesOneAccountPerHost() {
        let id = UUID()
        let store = KeychainImageHostSecretStore()
        XCTAssertEqual(KeychainImageHostSecretStore.account(for: id), "image-host-\(id.uuidString.lowercased())")
        store.setSecret("abc", for: id)
        XCTAssertEqual(store.secret(for: id), "abc")
        store.deleteSecret(for: id)
        XCTAssertNil(store.secret(for: id))
    }

    func testSecretMaskShowsOnlyTheLastFourCharacters() {
        XCTAssertEqual(ImageHostSecretMask.masked("abcdefgh1234"), "••••••••1234")
        XCTAssertEqual(ImageHostSecretMask.masked("abc"), "•••")
    }

    // MARK: Errors

    func testS3ErrorsBecomeReadableReasons() {
        func body(_ code: String) -> Data {
            Data("<?xml version=\"1.0\"?><Error><Code>\(code)</Code><Message>m</Message></Error>".utf8)
        }
        XCTAssertEqual(ImageHostError.from(status: 403, body: body("SignatureDoesNotMatch")), .invalidCredentials)
        XCTAssertEqual(ImageHostError.from(status: 403, body: body("InvalidAccessKeyId")), .invalidCredentials)
        XCTAssertEqual(ImageHostError.from(status: 403, body: body("AccessDenied")), .accessDenied)
        XCTAssertEqual(ImageHostError.from(status: 404, body: body("NoSuchBucket")), .noSuchBucket)
        XCTAssertEqual(ImageHostError.from(status: 403, body: body("RequestTimeTooSkewed")), .clockSkew)
        XCTAssertEqual(ImageHostError.from(status: 403, body: Data()), .accessDenied)
        XCTAssertEqual(ImageHostError.from(status: 401, body: Data()), .invalidCredentials)
        XCTAssertEqual(ImageHostError.from(status: 500, body: body("InternalError")),
                       .server(status: 500, code: "InternalError"))
        XCTAssertEqual(ImageHostError.from(status: 502, body: Data("<html>".utf8)), .server(status: 502, code: nil))
        XCTAssertEqual(S3ErrorBody.tag("Message", in: body("X")), "m")
        XCTAssertNil(S3ErrorBody.tag("Code", in: Data("<Code></Code>".utf8)))
    }

    func testTransportErrorsBecomeReadableReasons() {
        XCTAssertEqual(ImageHostError.from(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(ImageHostError.from(URLError(.timedOut)), .timedOut)
        XCTAssertEqual(ImageHostError.from(URLError(.cancelled)), .cancelled)
        XCTAssertEqual(ImageHostError.from(URLError(.cannotFindHost)), .unreachable)
        XCTAssertEqual(ImageHostError.from(URLError(.unsupportedURL)), .invalidEndpoint)
        XCTAssertEqual(ImageHostError.from(CancellationError()), .cancelled)
        XCTAssertEqual(ImageHostError.from(ImageHostError.noHost), .noHost)
        XCTAssertEqual(ImageHostError.from(NSError(domain: "x", code: 1)), .unreachable)
    }

    func testEveryErrorHasAMessageAndSettingsHint() {
        let all: [ImageHostError] = [.noHost, .missingSecret, .invalidEndpoint, .offline, .unreachable, .timedOut,
                                     .invalidCredentials, .accessDenied, .noSuchBucket, .clockSkew,
                                     .notPublic(status: 403), .server(status: 500, code: "X"),
                                     .server(status: 500, code: nil), .encodingFailed, .cancelled]
        for error in all {
            XCTAssertFalse(error.message.isEmpty)
            XCTAssertFalse(error.message.hasPrefix("imageHost."), "\(error) is not localized")
        }
        XCTAssertTrue(ImageHostError.invalidCredentials.needsSettings)
        XCTAssertFalse(ImageHostError.timedOut.needsSettings)
    }

    func testPNGPixelSizeReadsTheHeader() {
        XCTAssertEqual(PNGPixelSize(ImageHostFixtures.png), PNGPixelSize(width: 4, height: 3))
        XCTAssertNil(PNGPixelSize(Data("not a png".utf8)))
    }
}

private extension PNGPixelSize {
    init(width: Int, height: Int) {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8)
        for value in [width, height] {
            bytes += [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
        }
        self.init(Data(bytes))!
    }
}
