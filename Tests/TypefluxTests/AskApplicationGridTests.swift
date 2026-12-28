import SwiftUI
import Testing
@testable import Typeflux

@Suite("Application grid", .exclusiveUIState)
@MainActor
struct AskApplicationGridTests {
    @Test func geometryAndNavigation() {
        #expect(AskApplicationGrid.height(count: 0) == 0)
        #expect(AskApplicationGrid.height(count: 6) == 106)
        #expect(AskApplicationGrid.height(count: 8) == 220)
        #expect(AskApplicationGrid.move(2, delta: 1, count: 14) == 9)
        #expect(AskApplicationGrid.move(9, delta: -1, count: 14) == 2)
        #expect(AskApplicationGrid.move(8, delta: 1, count: 10) == 9)
        #expect(AskApplicationGrid.move(0, delta: -1, count: 10, horizontal: true) == 0)
        #expect(AskApplicationGrid.move(5, delta: 1, count: 10, horizontal: true) == 6)
        #expect(AskApplicationGrid.tracks.count == 7)
    }
    private var matches: [AskAppMatch] {
        (0..<14).map { index in
            AskAppMatch(entry: AskAppEntry(name: "App \(index)", url: URL(fileURLWithPath: "/Applications/App\(index).app"),
                                           bundleID: "app.\(index)", names: []), score: 1)
        }
    }

    @Test func onlyUnfilteredHomeUsesGridNavigation() {
        let apps = matches
        let home = AskLauncherHome.build(.init(applications: apps.map(\.entry)))
        let items = AskLauncherHome.items(home)
        #expect(AskLauncherHome.move(1, by: 1, in: items) == 8)
        #expect(AskLauncherHome.move(7, by: -1, in: items, horizontal: true) == 6)
        #expect(AskLauncherSuggestions.height(for: home) == 13 + 106 + 34 + AskApplicationGrid.height(count: 14))
        var results = AskQuickResults(apps: apps, lead: true)
        let itemsInSearch = AskQuickResultsView.listItems(for: results)
        #expect(itemsInSearch.map(\.index) == Array(0..<14))
        #expect(AskQuickResultsView.rowHeight(.app(0), in: results) == AskQuickResultsView.appHeight)
        results.move(1)
        #expect(results.highlighted == 1)
        results.move(-1)
        #expect(results.highlighted == 0)
    }

}
