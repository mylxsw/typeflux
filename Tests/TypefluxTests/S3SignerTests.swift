@testable import Typeflux
import XCTest

/// The signing examples from the AWS S3 documentation ("Signature Calculations for the Authorization Header"
/// and "Authenticating Requests: Using Query Parameters").
final class S3SignerTests: XCTestCase {
    private let credentials = S3Credentials(accessKeyID: "AKIAIOSFODNN7EXAMPLE",
                                            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
    /// Fri, 24 May 2013 00:00:00 GMT.
    private let date = Date(timeIntervalSince1970: 1_369_353_600)

    private func signature(_ authorization: String?) -> String? {
        authorization?.components(separatedBy: "Signature=").last
    }

    func testGetObjectWithRangeMatchesAWSExample() {
        let request = S3Request(method: "GET", scheme: "https", host: "examplebucket.s3.amazonaws.com",
                                path: "/test.txt", headers: ["Range": "bytes=0-9"])
        let signed = S3Signer.sign(request, payloadHash: S3Signer.emptyPayloadHash, credentials: credentials,
                                   region: "us-east-1", date: date)
        let authorization = signed.headers["Authorization"]
        XCTAssertEqual(signature(authorization), "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
        XCTAssertTrue(authorization?.contains("SignedHeaders=host;range;x-amz-content-sha256;x-amz-date") == true)
        XCTAssertTrue(authorization?.contains("Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request") == true)
        XCTAssertEqual(signed.headers["x-amz-date"], "20130524T000000Z")
    }

    func testPutObjectMatchesAWSExample() {
        let body = Data("Welcome to Amazon S3.".utf8)
        let request = S3Request(method: "PUT", scheme: "https", host: "examplebucket.s3.amazonaws.com",
                                path: "/test$file.text",
                                headers: ["Date": "Fri, 24 May 2013 00:00:00 GMT",
                                          "x-amz-storage-class": "REDUCED_REDUNDANCY"])
        let hash = AskTranslationSigning.sha256Hex(body)
        XCTAssertEqual(hash, "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072")
        let signed = S3Signer.sign(request, payloadHash: hash, credentials: credentials, region: "us-east-1",
                                   date: date)
        XCTAssertEqual(signature(signed.headers["Authorization"]),
                       "98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd")
        XCTAssertEqual(signed.url.absoluteString, "https://examplebucket.s3.amazonaws.com/test%24file.text")
    }

    func testPresignedURLMatchesAWSExample() {
        let request = S3Request(method: "GET", scheme: "https", host: "examplebucket.s3.amazonaws.com",
                                path: "/test.txt")
        let url = S3Signer.presign(request, credentials: credentials, region: "us-east-1", expires: 86400, date: date)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["X-Amz-Signature"], "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404")
        XCTAssertEqual(query["X-Amz-Expires"], "86400")
        XCTAssertEqual(query["X-Amz-SignedHeaders"], "host")
        XCTAssertTrue(url.absoluteString.contains("X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request"))
    }

    func testPresignClampsExpiryToSevenDays() {
        let request = S3Request(method: "GET", scheme: "https", host: "h", path: "/k")
        let url = S3Signer.presign(request, credentials: credentials, region: "auto", expires: 30 * 86400, date: date)
        XCTAssertTrue(url.absoluteString.contains("X-Amz-Expires=604800"))
    }

    func testCanonicalFormsEncodeReservedCharacters() {
        XCTAssertEqual(S3Signer.encodePath("/a b/c+d/é.png"), "/a%20b/c%2Bd/%C3%A9.png")
        XCTAssertEqual(S3Signer.encodePath("key"), "/key")
        XCTAssertEqual(S3Signer.canonicalQuery([("b", "2"), ("a", "x y"), ("a", "1")]), "a=1&a=x%20y&b=2")
        let headers = S3Signer.canonicalHeaders(S3Request(method: "GET", scheme: "http", host: "127.0.0.1:9000",
                                                          path: "/", headers: ["X-Custom": "  a   b ",
                                                                               "Authorization": "old"]))
        XCTAssertEqual(headers.lines, "host:127.0.0.1:9000\nx-custom:a b\n")
        XCTAssertEqual(headers.signed, "host;x-custom")
    }

    func testURLRequestCarriesHeadersButNotHost() {
        let request = S3Request(method: "PUT", scheme: "http", host: "127.0.0.1:9000", path: "/b/k.png",
                                query: [("x", "1")], headers: ["Host": "ignored", "Content-Type": "image/png"])
        let urlRequest = request.urlRequest
        XCTAssertEqual(urlRequest.url?.absoluteString, "http://127.0.0.1:9000/b/k.png?x=1")
        XCTAssertEqual(urlRequest.httpMethod, "PUT")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Content-Type"), "image/png")
        XCTAssertNil(urlRequest.value(forHTTPHeaderField: "Host"))
        XCTAssertEqual(request, request)
    }
}
