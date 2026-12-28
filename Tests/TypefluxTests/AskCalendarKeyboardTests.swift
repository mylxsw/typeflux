import AppKit
import Testing
@testable import Typeflux

@Suite("Calendar navigation from the real editor", .serialized, .exclusiveUIState)
@MainActor
struct AskCalendarKeyboardTests {

    @Test func `event open failure falls back without closing on total failure`() throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let model = fixture.model
        var opened: [URL] = []
        model.calendarLauncher.openURL = { opened.append($0); return false }
        let event = CalendarFixtures.events[1]
        #expect(model.performCalendarEffect(.open(event.start, event: event, join: true)) == .stay)
        #expect(try opened == [#require(event.meeting), CalendarLinks.day(event.start)])
        opened = []
        #expect(model.performCalendarEffect(.open(event.start, event: nil, join: false)) == .stay)
        #expect(opened == [CalendarLinks.day(event.start)])
        opened = []
        model.calendarLauncher.openURL = { opened.append($0); return opened.count == 2 }
        #expect(model.performCalendarEffect(.open(event.start, event: event, join: false)) == .close)
        #expect(opened == [CalendarLinks.event(event), CalendarLinks.day(event.start)])
        model.calendarLauncher.openURL = { opened.append($0); return true }
        #expect(model.performCalendarEffect(.settings) == .stay)
        #expect(opened.last?.scheme == "x-apple.systempreferences")
        model.hideCalendarEvents()
    }
}
