import AppKit
import Foundation
@testable import Typeflux

/// Answers image host requests from a closure and records what was sent.
final class FakeImageHostTransport: ImageHostTransport, @unchecked Sendable {
    struct Sent {
        let request: URLRequest
        let body: Data?
    }

    private let lock = NSLock()
    private var sent: [Sent] = []
    private let respond: @Sendable (URLRequest) throws -> (Int, Data)
    /// Waits this long before answering, so a test can cancel mid-flight.
    var delay: Duration?

    init(respond: @escaping @Sendable (URLRequest) throws -> (Int, Data) = { _ in (200, Data()) }) {
        self.respond = respond
    }

    var requests: [Sent] { lock.withLock { sent } }

    func send(_ request: URLRequest, body: Data?, progress: (@Sendable (Double) -> Void)?) async throws
        -> (Data, HTTPURLResponse) {
        lock.withLock { sent.append(Sent(request: request, body: body)) }
        progress?(0.5)
        if let delay { try await Task.sleep(for: delay) }
        try Task.checkCancellation()
        let (status, data) = try respond(request)
        progress?(1)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

final class InMemoryImageHostSecrets: ImageHostSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID: String] = [:]

    func secret(for id: UUID) -> String? { lock.withLock { values[id] } }
    func setSecret(_ secret: String, for id: UUID) { lock.withLock { values[id] = secret } }
    func deleteSecret(for id: UUID) { lock.withLock { values[id] = nil } }
}

enum ImageHostFixtures {
    static func defaults() -> UserDefaults {
        let name = "ImageHostTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    static func minio(name: String = "Local MinIO", linkKind: ImageHost.LinkKind = .public) -> ImageHost {
        ImageHost(name: name, provider: .minio, endpoint: "http://127.0.0.1:9000", bucket: "shots",
                  accessKeyID: "minioadmin", linkKind: linkKind)
    }

    /// A real 4×3 PNG.
    static let png: Data = {
        let context = CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 3))
        return try! ScreenshotImageExporter.png(context.makeImage()!, scale: 1)
    }()
}
