import AppKit
@testable import Typeflux
import XCTest

@MainActor
final class ScreenshotBackgroundRemovalTransitionTests: XCTestCase {
    private func alpha(_ progress: CGFloat) throws -> [UInt8] {
        let image = try XCTUnwrap(ScreenshotBackgroundDissolve.mask(width: 32, height: 24, progress: progress))
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        return stride(from: 3, to: data.count, by: 4).map { data[$0] }
    }

    func testDissolveStartsOpaqueEndsTransparentAndNeverReappears() throws {
        let start = try alpha(0)
        let middle = try alpha(0.5)
        let later = try alpha(0.8)
        let end = try alpha(1)
        XCTAssertTrue(start.allSatisfy { $0 == 255 })
        XCTAssertTrue(end.allSatisfy { $0 == 0 })
        XCTAssertTrue(middle.contains(0))
        XCTAssertTrue(middle.contains(255))
        XCTAssertTrue(middle.contains { $0 > 0 && $0 < 255 }, "Particles fade through soft edges")
        XCTAssertTrue(zip(middle, later).allSatisfy { $0 >= $1 })
        XCTAssertEqual(try alpha(0.5), middle, "Noise stays fixed instead of flickering between frames")
        XCTAssertEqual(try alpha(-1), start)
        XCTAssertEqual(try alpha(2), end)
        XCTAssertNil(ScreenshotBackgroundDissolve.mask(width: 0, height: 2, progress: 0))
    }

}
