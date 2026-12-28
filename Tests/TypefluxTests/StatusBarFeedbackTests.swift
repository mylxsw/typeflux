import Foundation
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct StatusBarFeedbackTests {
    private typealias UI = SettingsBehaviorTestSupport

    @Test func `feedback opens external destinations and preserves the guide state`() async throws {
        try await UI.withFixture { settings in
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            var urls: [URL] = []
            let controller = StatusBarController(
                appState: AppStateStore(), settingsStore: settings,
                historyStore: FileHistoryStore(baseDir: directory), onOpenFeedbackURL: { urls.append($0) }
            )
            let guide = HelpGuideModel(sources: .init(keywords: { _ in [] }, usage: { [:] },
                                                     settings: settings, permissions: { [] }))
            guide.actions.openFeedback = { controller.showFeedback($0) }
            guide.prepare(query: "feedback")
            defer { guide.dismissed() }
            for destination in [FeedbackDestination.email, .github] {
                controller.showFeedback(destination)
                guide.openFeedback(destination)
                let url = try #require(destination.url)
                #expect(urls.suffix(2) == [url, url])
                #expect(guide.isPresented && guide.query == "feedback")
            }
        }
    }

    @Test func `feedback choices preserve the existing email and GitHub links`() throws {
        #expect(FeedbackDestination.direct.url == nil)
        #expect(FeedbackDestination.allCases.map(\.id) == ["direct", "email", "github"])
        #expect(FeedbackDestination.github.url?.absoluteString == "https://github.com/mylxsw/typeflux/issues/new")
        let email = try #require(FeedbackDestination.email.url)
        let components = try #require(URLComponents(url: email, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "mailto" && components.path == "mylxsw@aicode.cc")
        #expect(components.queryItems == [
            URLQueryItem(name: "subject", value: "Typeflux Feedback"),
            URLQueryItem(name: "body", value: "Hi,\n\nI want to share some feedback about Typeflux:\n")
        ])
        for language in AppLanguage.allCases {
            #expect(FeedbackDestination.allCases.allSatisfy {
                AppLocalization.shared.string("sidebar.feedback.\($0.rawValue)Option", in: language)
                    != "sidebar.feedback.\($0.rawValue)Option"
            })
        }
    }
}
