import AppKit
@testable import Typeflux
import XCTest

final class ScreenshotUploadFlowTests: XCTestCase {
    private let first = ScreenshotUploadTarget(id: UUID(), name: "Blog", provider: .r2, isDefault: true)
    private let second = ScreenshotUploadTarget(id: UUID(), name: "Work", provider: .s3, isDefault: false)
    private var targets: [ScreenshotUploadTarget] { [first, second] }

    func testTargetsMarkTheDefaultHost() {
        let a = ImageHostFixtures.minio(name: "A"), b = ImageHostFixtures.minio(name: "B")
        let settings = ImageHostSettings(hosts: [a, b], defaultHostID: b.id)
        XCTAssertEqual(ScreenshotUploadTarget.targets(from: settings).map(\.isDefault), [false, true])
        XCTAssertEqual(ScreenshotUploadTarget.targets(from: settings).map(\.name), ["A", "B"])
        XCTAssertTrue(ScreenshotUploadTarget.targets(from: ImageHostSettings()).isEmpty)
    }

    func testUploadWithoutHostsAsksToAddOne() {
        var flow = ScreenshotUploadFlow()
        XCTAssertEqual(flow.request(nil, targets: [], uncovered: 0), .none)
        XCTAssertEqual(flow.prompt, .noHost)
        XCTAssertTrue(flow.isActive)
        XCTAssertEqual(flow.handleKey(36, modifiers: [], targets: [], uncovered: 0), .openSettings)
        XCTAssertFalse(flow.isActive)
    }

    func testCleanUploadGoesStraightThrough() {
        var flow = ScreenshotUploadFlow()
        XCTAssertEqual(flow.request(nil, targets: targets, uncovered: 0), .upload(hostID: nil, redact: false))
        XCTAssertEqual(flow.request(second.id, targets: targets, uncovered: 0), .upload(hostID: second.id, redact: false))
        XCTAssertEqual(flow.request(UUID(), targets: targets, uncovered: 0), .none, "an unknown host is ignored")
        XCTAssertFalse(flow.isActive)
    }

    func testSensitiveInformationIsConfirmedFirst() {
        var flow = ScreenshotUploadFlow()
        XCTAssertEqual(flow.request(second.id, targets: targets, uncovered: 2), .none)
        XCTAssertEqual(flow.prompt, .sensitive(count: 2, hostID: second.id))
        XCTAssertEqual(flow.confirm(redact: true), .upload(hostID: second.id, redact: true))
        XCTAssertNil(flow.prompt)
        XCTAssertEqual(flow.confirm(redact: false), .none)

        _ = flow.request(nil, targets: targets, uncovered: 1)
        XCTAssertEqual(flow.confirm(redact: false), .upload(hostID: nil, redact: false))
        _ = flow.request(nil, targets: targets, uncovered: 1)
        XCTAssertEqual(flow.handleKey(76, modifiers: [], targets: targets, uncovered: 1),
                       .upload(hostID: nil, redact: true), "enter mosaics and uploads")
    }

    func testKeys() {
        var flow = ScreenshotUploadFlow()
        let u = ScreenshotUploadFlow.keyU
        XCTAssertNil(flow.handleKey(0, modifiers: [], targets: targets, uncovered: 0), "other keys pass through")
        XCTAssertNil(flow.handleKey(u, modifiers: .command, targets: targets, uncovered: 0))
        XCTAssertEqual(flow.handleKey(u, modifiers: [], targets: targets, uncovered: 0), .upload(hostID: nil, redact: false))

        XCTAssertEqual(flow.handleKey(u, modifiers: .shift, targets: targets, uncovered: 0), ScreenshotUploadFlow.Step.none)
        XCTAssertTrue(flow.showsMenu)
        XCTAssertEqual(flow.handleKey(25, modifiers: [], targets: targets, uncovered: 0), ScreenshotUploadFlow.Step.none,
                       "9 with two hosts does nothing")
        XCTAssertTrue(flow.showsMenu)
        XCTAssertEqual(flow.handleKey(19, modifiers: [], targets: targets, uncovered: 0),
                       .upload(hostID: second.id, redact: false), "2 picks the second host")
        XCTAssertFalse(flow.showsMenu)

        flow.toggleMenu(targets: targets)
        XCTAssertEqual(flow.handleKey(53, modifiers: [], targets: targets, uncovered: 0), ScreenshotUploadFlow.Step.none)
        XCTAssertFalse(flow.isActive)
        XCTAssertNil(flow.handleKey(53, modifiers: [], targets: targets, uncovered: 0), "esc closes the editor again")

        flow.toggleMenu(targets: [])
        XCTAssertEqual(flow.prompt, .noHost)
        XCTAssertFalse(flow.showsMenu)
        flow.toggleMenu(targets: targets)
        flow.toggleMenu(targets: targets)
        XCTAssertFalse(flow.showsMenu)
        XCTAssertEqual(flow.openSettings(), .openSettings)
    }
}
