import AppKit
import SwiftUI
@testable import Typeflux
import TypefluxChat
import XCTest

@MainActor
final class ModelIconTests: XCTestCase {
    func testModelFamilyPrecedesProviderAndImagesAreCached() throws {
        let provider = RegisteredProvider(id: "router", name: "OpenRouter", remote: .openRouter)
        let icon = ModelIcon(model: .init(id: "claude-sonnet-4", name: "Claude Sonnet"), provider: provider)
        XCTAssertEqual(icon.descriptor.resourceKey, "claude")
        for dark in [false, true] {
            let first = try XCTUnwrap(ModelIcon.image(for: icon.descriptor, dark: dark))
            XCTAssertGreaterThan(first.size.width, 0)
            XCTAssertTrue(ModelIcon.image(for: icon.descriptor, dark: dark) === first)
        }
        let unknown = ModelIcon(model: .init(id: "unknown", name: "Private model"),
                                provider: .init(id: "local", name: "Private", remote: .custom))
        XCTAssertEqual(unknown.descriptor, .provider)
        XCTAssertNil(ModelIcon.image(for: .generic, dark: false))
        XCTAssertNil(ModelIcon.image(for: .asset("missing", monochrome: true), dark: true))
    }

    func testEveryBundledIconDecodesInAppKit() throws {
        let first = try XCTUnwrap(ModelIconResolver.resolve(modelID: "claude").resourceURL(dark: false))
        let urls = try FileManager.default.contentsOfDirectory(at: first.deletingLastPathComponent(),
                                                               includingPropertiesForKeys: nil)
        let images = urls.filter { $0.pathExtension == "png" }
        XCTAssertEqual(images.count, 172)
        for url in images {
            let image = try XCTUnwrap(NSImage(contentsOf: url), url.lastPathComponent)
            XCTAssertNotNil(image.cgImage(forProposedRect: nil, context: nil, hints: nil), url.lastPathComponent)
        }
    }

}
