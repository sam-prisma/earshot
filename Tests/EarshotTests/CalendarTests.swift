import Foundation
import Testing
@testable import Earshot

extension ScratchCalls {
    @Test func calendarSuggestionsOnly() throws {
        let suite = "CalendarTests." + UUID().uuidString
        let old = Settings.d
        Settings.d = try #require(UserDefaults(suiteName: suite))
        defer { Settings.d.removePersistentDomain(forName: suite); Settings.d = old }
        Settings.registerDefaults()
        let moment = Date()
        var page = samplePage()
        page.meta.roster = nil
        page.meta.title = nil
        let url = try #require(URL(string: "https://meet.google.com/abc-defg-jkl?authuser=4"))
        let meeting = try #require(CalendarNames.key(url))
        let query = CalendarNames.Query(started: moment, meeting: meeting)
        let slot = CalendarNames.Event(start: moment.addingTimeInterval(-180), end: moment.addingTimeInterval(480),
                                       allowed: true, title: "Field guide review",
                                       names: ["Robin Dale", "secret@example.invalid", "Huddles"], meetings: [meeting])
        #expect(!CalendarNames.enabled)
        CalendarNames.apply(query, to: &page.meta) { _ in Issue.record("Read before opt-in"); return [slot] }
        #expect(page.meta.title == nil && page.meta.invited == nil)
        Settings.d.set(true, forKey: "calendarNames")
        CalendarNames.apply(query, to: &page.meta) { _ in [slot] }
        #expect(page.meta.title == slot.title && page.meta.invited == ["Robin Dale"])
        #expect(page.meta.roster == nil && page.meta.speakerNames == nil)
        #expect(!page.markdown.contains("Robin Dale"))
        #expect(try !FollowUp.facts(page).contains("Robin Dale"))
        let doc = NotesDoc.markdown(try #require(page.notes), meta: page.meta, owner: page.owner, names: page.names)
        #expect(!doc.markdown.contains("Robin Dale"))
        let saved = String(decoding: try JSONEncoder().encode(page.meta), as: UTF8.self)
        #expect(!saved.contains("@") && !saved.contains("authuser") && !saved.contains("abc-defg"))
        let timeOnly = CalendarNames.Query(started: moment, meeting: nil)
        #expect(CalendarNames.match(timeOnly, events: [slot]) != nil)
        var other = slot
        other.meetings = []
        #expect(CalendarNames.match(query, events: [other]) == nil)
        other.meetings = ["meet/xyz-abcd-efg"]
        #expect(CalendarNames.match(query, events: [other]) == nil)
        #expect(CalendarNames.match(query, events: [slot, other]) == nil)
        other.allowed = false
        #expect(CalendarNames.match(timeOnly, events: [other]) == nil)
        #expect(CalendarNames.match(timeOnly, events: [slot, other]) == nil)
        other = slot
        other.allDay = true
        #expect(CalendarNames.match(query, events: [other]) == nil)
        other = .init(start: slot.start, end: moment, allowed: true)
        #expect(CalendarNames.match(query, events: [other]) == nil)
        #expect(CalendarNames.permitted(privacy: 0, title: slot.title))
        #expect(!CalendarNames.permitted(privacy: 2, title: slot.title))
        #expect(!CalendarNames.permitted(privacy: nil, title: slot.title))
        for title in ["Private", "Busy", "Confidential briefing", "email@example.invalid", "See meet.google.com/path"] {
            #expect(!CalendarNames.permitted(privacy: 0, title: title))
        }
        #expect(CalendarNames.key(try #require(URL(string: "https://us02web.zoom.us/j/123456789?pwd=secret"))) == "zoom/123456789")
    }
}
