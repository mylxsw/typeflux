import Foundation

struct S3Credentials: Equatable, Sendable {
    var accessKeyID: String
    var secretAccessKey: String
}

/// One request to an S3-compatible service, before it is signed. `path` is not percent encoded.
struct S3Request: Equatable, Sendable {
    var method: String
    var scheme: String
    /// The host, with the port when it is not the scheme's default: "127.0.0.1:9000".
    var host: String
    var path: String
    var query: [(String, String)] = []
    var headers: [String: String] = [:]

    static func == (lhs: S3Request, rhs: S3Request) -> Bool {
        lhs.method == rhs.method && lhs.scheme == rhs.scheme && lhs.host == rhs.host && lhs.path == rhs.path
            && lhs.query.map { [$0.0, $0.1] } == rhs.query.map { [$0.0, $0.1] } && lhs.headers == rhs.headers
    }

    var url: URL {
        var text = "\(scheme)://\(host)\(S3Signer.encodePath(path))"
        if !query.isEmpty { text += "?" + S3Signer.canonicalQuery(query) }
        return URL(string: text)!
    }

    var urlRequest: URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers where name.lowercased() != "host" {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }
}

/// AWS Signature Version 4 for S3: signed headers for requests the app sends, presigned query strings
/// for links it hands out.
enum S3Signer {
    static let algorithm = "AWS4-HMAC-SHA256"
    static let unsignedPayload = "UNSIGNED-PAYLOAD"
    static let emptyPayloadHash = AskTranslationSigning.sha256Hex(Data())

    /// Adds `x-amz-date`, `x-amz-content-sha256` and `Authorization` to the request.
    static func sign(_ request: S3Request, payloadHash: String, credentials: S3Credentials, region: String,
                     date: Date = Date()) -> S3Request {
        var signed = request
        let amzDate = AskTranslationSigning.utc(date, "yyyyMMdd'T'HHmmss'Z'")
        signed.headers["x-amz-date"] = amzDate
        signed.headers["x-amz-content-sha256"] = payloadHash
        let canonical = canonicalHeaders(signed)
        let scope = scope(date: date, region: region)
        let signature = signature(canonicalRequest: canonicalRequest(signed, canonicalHeaders: canonical,
                                                                     payloadHash: payloadHash),
                                  amzDate: amzDate, scope: scope, date: date, region: region, credentials: credentials)
        signed.headers["Authorization"] = "\(algorithm) Credential=\(credentials.accessKeyID)/\(scope), "
            + "SignedHeaders=\(canonical.signed), Signature=\(signature)"
        return signed
    }

    /// A link anyone can open until `expires` seconds after `date`; SigV4 allows at most seven days.
    static func presign(_ request: S3Request, credentials: S3Credentials, region: String, expires: TimeInterval,
                        date: Date = Date()) -> URL {
        var signed = request
        let amzDate = AskTranslationSigning.utc(date, "yyyyMMdd'T'HHmmss'Z'")
        let scope = scope(date: date, region: region)
        let canonical = canonicalHeaders(signed)
        signed.query += [
            ("X-Amz-Algorithm", algorithm),
            ("X-Amz-Credential", "\(credentials.accessKeyID)/\(scope)"),
            ("X-Amz-Date", amzDate),
            ("X-Amz-Expires", String(Int(min(max(expires, 1), 604_800)))),
            ("X-Amz-SignedHeaders", canonical.signed)
        ]
        let signature = signature(canonicalRequest: canonicalRequest(signed, canonicalHeaders: canonical,
                                                                     payloadHash: unsignedPayload),
                                  amzDate: amzDate, scope: scope, date: date, region: region, credentials: credentials)
        signed.query.append(("X-Amz-Signature", signature))
        return signed.url
    }

    // MARK: - Canonical form

    static func canonicalRequest(_ request: S3Request, canonicalHeaders: (lines: String, signed: String),
                                 payloadHash: String) -> String {
        [request.method.uppercased(), encodePath(request.path), canonicalQuery(request.query),
         canonicalHeaders.lines, canonicalHeaders.signed, payloadHash].joined(separator: "\n")
    }

    /// The headers, lowercased and sorted, each line ending in a newline, plus the signed header list.
    static func canonicalHeaders(_ request: S3Request) -> (lines: String, signed: String) {
        var headers: [String: String] = ["host": request.host]
        for (name, value) in request.headers where name.lowercased() != "authorization" {
            let collapsed = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            headers[name.lowercased()] = collapsed
        }
        let names = headers.keys.sorted()
        let lines = names.map { "\($0):\(headers[$0]!)\n" }.joined()
        return (lines, names.joined(separator: ";"))
    }

    static func canonicalQuery(_ query: [(String, String)]) -> String {
        let encoded: [(name: String, value: String)] = query.map { (encode($0.0), encode($0.1)) }
        let sorted = encoded.sorted { lhs, rhs in
            lhs.name == rhs.name ? lhs.value < rhs.value : lhs.name < rhs.name
        }
        return sorted.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
    }

    /// Percent encodes everything but the unreserved characters, keeping the slashes.
    static func encodePath(_ path: String) -> String {
        let absolute = path.hasPrefix("/") ? path : "/" + path
        return absolute.split(separator: "/", omittingEmptySubsequences: false).map { encode(String($0)) }
            .joined(separator: "/")
    }

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func scope(date: Date, region: String) -> String {
        "\(AskTranslationSigning.utc(date, "yyyyMMdd"))/\(region)/s3/aws4_request"
    }

    // swiftlint:disable:next function_parameter_count
    private static func signature(canonicalRequest: String, amzDate: String, scope: String, date: Date,
                                  region: String, credentials: S3Credentials) -> String {
        let stringToSign = [algorithm, amzDate, scope, AskTranslationSigning.sha256Hex(canonicalRequest)]
            .joined(separator: "\n")
        var key = AskTranslationSigning.hmac(Data("AWS4\(credentials.secretAccessKey)".utf8),
                                             AskTranslationSigning.utc(date, "yyyyMMdd"))
        key = AskTranslationSigning.hmac(key, region)
        key = AskTranslationSigning.hmac(key, "s3")
        key = AskTranslationSigning.hmac(key, "aws4_request")
        return AskTranslationSigning.hmacHex(key, stringToSign)
    }
}
