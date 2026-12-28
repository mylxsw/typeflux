import Foundation
@testable import Typeflux
import XCTest

@MainActor
final class BackgroundActivityUITests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        suites.forEach { UserDefaults().removePersistentDomain(forName: $0) }
        suites.removeAll()
        super.tearDown()
    }

    func testActivityRoutesActionsToItsOwner() throws {
        let center = try makeCenter()
        let source = FakeActivitySource()
        center.register(source)
        var opened: [BackgroundActivity.Route] = []
        center.onOpen = { opened.append($0) }
        var routed = makeActivity("agent", kind: .agent)
        routed.route = .conversation("c1")
        source.feed.publish([routed, makeActivity("download")])
        center.perform(.cancel, on: "download")
        center.perform(.open, on: "agent")
        XCTAssertEqual(source.performed.map(\.1), ["download"])
        XCTAssertEqual(opened, [.conversation("c1")])
    }

    func testMenuLayoutLimitsRowsAndKeepsTitles() {
        let activities = (0 ..< 6).map { makeActivity("t\($0)") }
        let layout = BackgroundActivityMenuLayout(activities: activities)

        XCTAssertEqual(layout.rows, ["t0", "t1", "t2", "t3"])
        XCTAssertEqual(layout.hiddenCount, 2)
        XCTAssertEqual(layout.titles["t2"], "T2")
        XCTAssertFalse(layout.isEmpty)

        let small = BackgroundActivityMenuLayout(activities: [makeActivity("x")])
        XCTAssertEqual(small.hiddenCount, 0)
        XCTAssertTrue(BackgroundActivityMenuLayout(activities: []).isEmpty)
    }

    func testMenuHidesRestingContentIndexAndShowsItWhenActionable() throws {
        let center = try makeCenter()
        let source = FakeActivitySource()
        center.register(source)
        let id = ContentIndexActivitySource.indexID

        source.feed.publish([makeActivity(id, kind: .index, state: .waiting)])
        XCTAssertNotNil(center.activity(id), "the task remains available in the background tasks window")
        XCTAssertTrue(BackgroundActivityMenuLayout(activities: center.activities).isEmpty)

        source.feed.publish([makeActivity(id, kind: .index)])
        XCTAssertEqual(BackgroundActivityMenuLayout(activities: center.activities).rows, [id])

        source.feed.publish([makeActivity(id, kind: .index, state: .paused)])
        XCTAssertTrue(BackgroundActivityMenuLayout(activities: center.activities).isEmpty)

        source.feed.publish([makeActivity(id, kind: .index, state: .failed)])
        XCTAssertEqual(BackgroundActivityMenuLayout(activities: center.activities).rows, [id])

        source.feed.publish([
            makeActivity(id, kind: .index, state: .paused),
            makeActivity("other", kind: .index, state: .paused)
        ])
        XCTAssertEqual(BackgroundActivityMenuLayout(activities: center.activities).rows, ["other"])
        XCTAssertEqual(BackgroundActivityMenuLayout(activities: center.activities).hiddenCount, 0)
    }

    func testAccessibilityTitleDescribesTasks() throws {
        let center = try makeCenter()
        let source = FakeActivitySource()
        center.register(source)
        XCTAssertEqual(StatusBarController.accessibilityTitle("Ready", center: center), "Ready")

        source.feed.publish([makeActivity("a"), makeActivity("f", state: .failed)])
        XCTAssertEqual(
            StatusBarController.accessibilityTitle("Ready", center: center),
            ["Ready", L("activity.accessibility", 1), L("activity.accessibility.attention")]
                .joined(separator: L("activity.accessibility.separator"))
        )
    }

    func testActivityActionsHaveLocalizedLabels() {
        for action in BackgroundActivity.Action.allCases {
            XCTAssertFalse(BackgroundActivityRowView.symbol(action).isEmpty)
            XCTAssertEqual(BackgroundActivityRowView.label(action), L("activity.action.\(action.rawValue)"))
            XCTAssertNotEqual(BackgroundActivityRowView.label(action), "activity.action.\(action.rawValue)")
        }
    }

    func testWindowCopy() {
        XCTAssertEqual(BackgroundActivityWindowView.groupTitle(.agent), L("activity.group.agent"))
        XCTAssertEqual(BackgroundActivityWindowView.groupTitle(.download), L("activity.group.download"))
        XCTAssertEqual(BackgroundActivityWindowView.groupTitle(.index), L("activity.group.index"))

        let now = Date(timeIntervalSince1970: 10000)
        let fresh = BackgroundActivityCompletion(activityID: "x", kind: .index, title: "X",
                                                 finishedAt: now.addingTimeInterval(-10))
        XCTAssertEqual(BackgroundActivityWindowView.finished(fresh, now: now),
                       L("activity.window.finished", L("activity.window.justNow")))
        let older = BackgroundActivityCompletion(activityID: "x", kind: .index, title: "X",
                                                 finishedAt: now.addingTimeInterval(-600))
        XCTAssertNotEqual(BackgroundActivityWindowView.finished(older, now: now),
                          L("activity.window.finished", L("activity.window.justNow")))
    }

    private func makeCenter() throws -> BackgroundActivityCenter {
        try BackgroundActivityCenter(settings: makeSettings().0, notifications: NoopLocalNotificationService(),
                                     coalesceInterval: 0)
    }

    private func makeSettings() throws -> (SettingsStore, String) {
        let suite = "BackgroundActivityUITests.\(UUID().uuidString)"
        suites.append(suite)
        return try (SettingsStore(defaults: XCTUnwrap(UserDefaults(suiteName: suite))), suite)
    }

}
