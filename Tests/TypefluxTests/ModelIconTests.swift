import AppKit
import SwiftUI
@testable import Typeflux
import TypefluxChat
import XCTest

@MainActor
final class ModelIconTests: XCTestCase {
    func testModelFamilyPrecedesProviderAndImagesAreCached() throws {
        let descriptor = ModelIconResolver.resolve(modelID: "claude-sonnet-4", displayName: "Claude Sonnet",
                                                   providerID: "openRouter")
        XCTAssertEqual(descriptor.resourceKey, "claude")
        for dark in [false, true] {
            let first = try XCTUnwrap(ModelIcon.image(for: descriptor, dark: dark))
            XCTAssertGreaterThan(first.size.width, 0)
            XCTAssertTrue(ModelIcon.image(for: descriptor, dark: dark) === first)
        }
        let unknown = ModelIconResolver.resolve(modelID: "unknown", displayName: "Private model", providerID: "custom")
        XCTAssertEqual(unknown, .provider)
        XCTAssertNil(ModelIcon.image(for: .generic, dark: false))
        XCTAssertNil(ModelIcon.image(for: .asset("missing", monochrome: true), dark: true))
    }

    func testEveryBundledIconDecodes() throws {
        let first = try XCTUnwrap(ModelIconResolver.resolve(modelID: "claude").resourceURL(dark: false))
        let urls = try FileManager.default.contentsOfDirectory(at: first.deletingLastPathComponent(),
                                                               includingPropertiesForKeys: nil)
        let images = urls.filter { $0.pathExtension == "png" }
        XCTAssertEqual(images.count, 172)
        for url in images {
            let data = try Data(contentsOf: url)
            XCTAssertNotNil(AskAttachmentFixture.decodeImage(data), url.lastPathComponent)
        }
    }

}
