import AppKit
@testable import Typeflux
import XCTest

@MainActor
final class ScreenshotUploadToastControllerTests: XCTestCase {
    func testVisibleJobsSkipCancelledAndKeepTheNewestThree() {
        func job(_ state: ImageHostUploadJob.State) -> ImageHostUploadJob {
            ImageHostUploadJob(id: UUID(), hostID: UUID(), hostName: "A", provider: .r2, state: state, format: .url,
                               png: Data(), pixelWidth: 1, pixelHeight: 1, createdAt: Date())
        }
        let jobs = [job(.failed(.offline)), job(.cancelled), job(.uploading(progress: 0)),
                    job(.succeeded(url: "https://x", expiresAt: nil)), job(.failed(.timedOut))]
        XCTAssertEqual(ScreenshotUploadToastController.visibleJobs(jobs).map(\.id),
                       [jobs[2].id, jobs[3].id, jobs[4].id])
        XCTAssertNotNil(ScreenshotUploadToastController.thumbnail(of: ImageHostFixtures.png))
        XCTAssertNil(ScreenshotUploadToastController.thumbnail(of: Data("x".utf8)))
    }
}
