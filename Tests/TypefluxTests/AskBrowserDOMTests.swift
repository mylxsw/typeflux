import Foundation

enum AskBrowserFixture {
    static var fixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/harness/fixtures/browser-observation.html")
    }
}
