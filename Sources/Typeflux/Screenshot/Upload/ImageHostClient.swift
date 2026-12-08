import Foundation

/// Why an upload or a connection test failed, in terms the user can act on.
enum ImageHostError: Error, Equatable, Sendable {
    case noHost
    case missingSecret
    case invalidEndpoint
    case offline
    case unreachable
    case timedOut
    case invalidCredentials
    case accessDenied
    case noSuchBucket
    case clockSkew
    /// The upload worked but the public link cannot be read: the bucket is not public.
    case notPublic(status: Int)
    case server(status: Int, code: String?)
    case encodingFailed
    case cancelled

    var message: String {
        switch self {
        case .noHost: L("imageHost.error.noHost")
        case .missingSecret: L("imageHost.error.missingSecret")
        case .invalidEndpoint: L("imageHost.error.invalidEndpoint")
        case .offline: L("imageHost.error.offline")
        case .unreachable: L("imageHost.error.unreachable")
        case .timedOut: L("imageHost.error.timedOut")
        case .invalidCredentials: L("imageHost.error.invalidCredentials")
        case .accessDenied: L("imageHost.error.accessDenied")
        case .noSuchBucket: L("imageHost.error.noSuchBucket")
        case .clockSkew: L("imageHost.error.clockSkew")
        case let .notPublic(status): L("imageHost.error.notPublic", status)
        case let .server(status, code): L("imageHost.error.server", code.map { "\(status) \($0)" } ?? "\(status)")
        case .encodingFailed: L("imageHost.error.encodingFailed")
        case .cancelled: L("imageHost.error.cancelled")
        }
    }

    /// Settings can fix it; a retry alone will not.
    var needsSettings: Bool {
        switch self {
        case .noHost, .missingSecret, .invalidEndpoint, .invalidCredentials, .accessDenied, .noSuchBucket,
             .notPublic: true
        default: false
        }
    }

    static func from(status: Int, body: Data) -> ImageHostError {
        let code = S3ErrorBody.code(in: body)
        switch code {
        case "InvalidAccessKeyId", "SignatureDoesNotMatch", "InvalidSecurity", "InvalidToken":
            return .invalidCredentials
        case "AccessDenied", "AllAccessDisabled": return .accessDenied
        case "NoSuchBucket": return .noSuchBucket
        case "RequestTimeTooSkewed": return .clockSkew
        default: break
        }
        switch status {
        case 401: return .invalidCredentials
        case 403: return .accessDenied
        default: return .server(status: status, code: code)
        }
    }

    static func from(_ error: Error) -> ImageHostError {
        if let error = error as? ImageHostError { return error }
        if error is CancellationError { return .cancelled }
        guard let urlError = error as? URLError else { return .unreachable }
        switch urlError.code {
        case .cancelled: return .cancelled
        case .timedOut: return .timedOut
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: return .offline
        case .badURL, .unsupportedURL: return .invalidEndpoint
        default: return .unreachable
        }
    }
}

enum S3ErrorBody {
    static func code(in body: Data) -> String? { tag("Code", in: body) }

    static func tag(_ name: String, in body: Data) -> String? {
        guard let text = String(data: body.prefix(16384), encoding: .utf8),
              let start = text.range(of: "<\(name)>"),
              let end = text.range(of: "</\(name)>", range: start.upperBound ..< text.endIndex) else { return nil }
        let value = text[start.upperBound ..< end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

extension ImageHost {
    /// Scheme, host with port, and any path prefix of the endpoint.
    struct Endpoint: Equatable, Sendable {
        var scheme: String
        var host: String
        var basePath: String
    }

    func resolvedEndpoint() throws -> Endpoint {
        var text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("<"), !text.contains(" ") else { throw ImageHostError.invalidEndpoint }
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text), let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = components.host, !host.isEmpty
        else { throw ImageHostError.invalidEndpoint }
        let hostWithPort = components.port.map { "\(host):\($0)" } ?? host
        let base = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        return Endpoint(scheme: scheme, host: hostWithPort, basePath: base)
    }

    /// The unsigned request for an object, path style or virtual hosted as the host is set up.
    func objectRequest(method: String, key: String) throws -> S3Request {
        let bucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bucket.isEmpty, !bucket.contains("/") else { throw ImageHostError.noSuchBucket }
        let endpoint = try resolvedEndpoint()
        if usesPathStyle {
            return S3Request(method: method, scheme: endpoint.scheme, host: endpoint.host,
                             path: "\(endpoint.basePath)/\(bucket)/\(key)")
        }
        // An endpoint that already names the bucket is not prefixed twice.
        let host = endpoint.host.hasPrefix(bucket + ".") ? endpoint.host : "\(bucket).\(endpoint.host)"
        return S3Request(method: method, scheme: endpoint.scheme, host: host, path: "\(endpoint.basePath)/\(key)")
    }

    /// The link handed out for an uploaded object.
    func link(for key: String, credentials: S3Credentials, date: Date = Date()) throws -> URL {
        switch linkKind {
        case .presigned:
            return try S3Signer.presign(objectRequest(method: "GET", key: key), credentials: credentials,
                                        region: signingRegion, expires: presignExpiry, date: date)
        case .public:
            var domain = customDomain.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !domain.isEmpty else { return try objectRequest(method: "GET", key: key).url }
            if !domain.contains("://") { domain = "https://" + domain }
            while domain.hasSuffix("/") { domain.removeLast() }
            guard let url = URL(string: domain + S3Signer.encodePath(key)), url.host != nil else {
                throw ImageHostError.invalidEndpoint
            }
            return url
        }
    }

    /// The region the signature is scoped to; R2 and most others accept "auto" or "us-east-1".
    var signingRegion: String {
        let trimmed = region.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "us-east-1" : trimmed
    }
}

/// Sends a request and reports upload progress. The live one is a `URLSession`; tests use a fake.
protocol ImageHostTransport: Sendable {
    func send(_ request: URLRequest, body: Data?, progress: (@Sendable (Double) -> Void)?) async throws
        -> (Data, HTTPURLResponse)
}

final class URLSessionImageHostTransport: ImageHostTransport {
    private let session: URLSession

    init(timeout: TimeInterval = 60) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 5
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest, body: Data?, progress: (@Sendable (Double) -> Void)?) async throws
        -> (Data, HTTPURLResponse) {
        let delegate = progress.map(ProgressDelegate.init)
        let (data, response) = if let body {
            try await session.upload(for: request, from: body, delegate: delegate)
        } else {
            try await session.data(for: request, delegate: delegate)
        }
        guard let http = response as? HTTPURLResponse else { throw ImageHostError.unreachable }
        return (data, http)
    }

    private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let report: @Sendable (Double) -> Void
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

        func urlSession(_: URLSession, task _: URLSessionTask, didSendBodyData _: Int64, totalBytesSent: Int64,
                        totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            report(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
        }
    }
}

/// Puts objects on, and reads and deletes them from, one S3-compatible host.
struct ImageHostClient: Sendable {
    static let live = ImageHostClient(transport: URLSessionImageHostTransport())

    var transport: ImageHostTransport
    var now: @Sendable () -> Date = { Date() }

    /// Uploads the image and returns the link to it.
    func upload(_ data: Data, key: String, contentType: String, to host: ImageHost, credentials: S3Credentials,
                progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        var request = try host.objectRequest(method: "PUT", key: key)
        request.headers["Content-Type"] = contentType
        let cacheControl = host.cacheControl.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cacheControl.isEmpty { request.headers["Cache-Control"] = cacheControl }
        if host.setsPublicReadACL, host.linkKind == .public { request.headers["x-amz-acl"] = "public-read" }
        let date = now()
        let signed = S3Signer.sign(request, payloadHash: AskTranslationSigning.sha256Hex(data),
                                   credentials: credentials, region: host.signingRegion, date: date)
        try await perform(signed.urlRequest, body: data, progress: progress)
        return try host.link(for: key, credentials: credentials, date: date)
    }

    func delete(key: String, from host: ImageHost, credentials: S3Credentials) async throws {
        let signed = try S3Signer.sign(host.objectRequest(method: "DELETE", key: key),
                                       payloadHash: S3Signer.emptyPayloadHash, credentials: credentials,
                                       region: host.signingRegion, date: now())
        try await perform(signed.urlRequest, body: nil, progress: nil)
    }

    /// Writes, reads back through the link the user would get, and removes a 1×1 PNG.
    /// - Returns: how long the round trip took.
    @discardableResult
    func testConnection(_ host: ImageHost, credentials: S3Credentials) async throws -> TimeInterval {
        let started = Date()
        let key = "typeflux-connection-test/\(ImageHostPathTemplate.randomToken(length: 12)).png"
        let link = try await upload(Self.testImage, key: key, contentType: "image/png", to: host,
                                    credentials: credentials)
        var read = URLRequest(url: link)
        read.httpMethod = "GET"
        read.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let readResult: Result<(Data, HTTPURLResponse), Error>
        do {
            readResult = try await .success(send(read, body: nil, progress: nil))
        } catch {
            readResult = .failure(error)
        }
        // The test object is removed whether or not it could be read; a failed delete is not the user's problem.
        try? await delete(key: key, from: host, credentials: credentials)
        let (_, response) = try readResult.get()
        guard (200 ..< 300).contains(response.statusCode) else {
            throw ImageHostError.notPublic(status: response.statusCode)
        }
        return Date().timeIntervalSince(started)
    }

    private func perform(_ request: URLRequest, body: Data?, progress: (@Sendable (Double) -> Void)?) async throws {
        let (data, response) = try await send(request, body: body, progress: progress)
        guard (200 ..< 300).contains(response.statusCode) else {
            throw ImageHostError.from(status: response.statusCode, body: data)
        }
    }

    private func send(_ request: URLRequest, body: Data?, progress: (@Sendable (Double) -> Void)?) async throws
        -> (Data, HTTPURLResponse) {
        do {
            try Task.checkCancellation()
            return try await transport.send(request, body: body, progress: progress)
        } catch {
            throw ImageHostError.from(error)
        }
    }

    /// A transparent 1×1 PNG.
    static let testImage = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
}
