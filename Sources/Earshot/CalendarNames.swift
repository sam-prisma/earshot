import EventKit
import Foundation

enum CalendarNames {
    static var enabled: Bool { Settings.d.bool(forKey: "calendarNames") }

    /// Called only from the toggle, never from startup or a recording.
    static func request() async -> Bool {
        guard Paths.scratch == nil else { return false }
        do { return try await EKEventStore().requestFullAccessToEvents() }
        catch { return false }
    }

    /// Only the normalized meeting identifier lives in memory during capture.
    /// Never put it, a calendar identifier or a conference URL in SessionMeta.
    struct Query {
        let started: Date
        let meeting: String?
    }

    struct Event {
        let start: Date
        let end: Date
        var allDay = false
        var allowed = false
        var title = ""
        var names: [String] = []
        var meetings = Set<String>()
    }

    static func key(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return nil }
        let path = Array(url.pathComponents.dropFirst())
        if host == "meet.google.com", let code = path.first?.lowercased(),
           code.range(of: #"^[a-z]{3,4}-[a-z]{3,4}-[a-z]{3,4}$"#, options: .regularExpression) != nil {
            return "meet/" + code
        }
        if host == "zoom.us" || host.hasSuffix(".zoom.us"),
           let id = path.first(where: { $0.count >= 8 && $0.allSatisfy(\.isNumber) }) { return "zoom/" + id }
        if ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"].contains(host),
           let i = path.firstIndex(where: { ["meetup-join", "meet"].contains($0) }), path.indices.contains(i+1) {
            return "teams/" + path[i+1]
        }
        if host.hasSuffix(".webex.com"), path.count >= 2 { return host + "/" + path.joined(separator: "/") }
        return nil
    }

    static func permitted(privacy: Int?, title: String) -> Bool {
        guard privacy == 0, !title.isEmpty,
              title.range(of: #"(?i)\b(private|confidential|busy|personal)\b"#, options: .regularExpression) == nil,
              !title.contains("@"), !title.contains("://"), !title.contains("www."),
              title.range(of: #"(?i)\b[\w.-]+\.[a-z]{2,}/"#, options: .regularExpression) == nil else { return false }
        return true
    }

    static func match(_ query: Query, events: [Event]) -> Event? {
        let candidates = events.filter { !$0.allDay && $0.start <= query.started && query.started < $0.end }
        guard candidates.count == 1, let event = candidates.first, event.allowed else { return nil }
        if let key = query.meeting, event.meetings != [key] { return nil }
        return event
    }

    static func apply(_ query: Query?, to meta: inout SessionMeta, read: (Date) -> [Event] = events) {
        guard enabled, let query, let event = match(query, events: read(query.started)), enabled else { return }
        meta.title = Notes.clean(event.title, max: 120)
        let names = event.names.compactMap { name -> String? in
            guard !name.contains("@"), !name.contains("/"), !name.contains(":") else { return nil }
            return Participants.personName(name)
        }
        meta.invited = Array(Set(names)).sorted()
    }

    private static func events(_ instant: Date) -> [Event] {
        guard Paths.scratch == nil, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let store = EKEventStore()
        let predicate = store.predicateForEvents(withStart: instant.addingTimeInterval(-1),
                                                 end: instant.addingTimeInterval(1), calendars: nil)
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return store.events(matching: predicate).compactMap { event in
            guard !event.isAllDay, event.status != .canceled, let start = event.startDate, let end = event.endDate else { return nil }
            var filtered = Event(start: start, end: end)
            // EventKit has no public sensitivity field. Where its read-only
            // privacyLevel getter exists, accept only the default level. An
            // unknown or restricted event still blocks ambiguous matches.
            guard event.responds(to: NSSelectorFromString("privacyLevel")),
                  let level = event.value(forKey: "privacyLevel") as? NSNumber, level.intValue == 0,
                  let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  permitted(privacy: level.intValue, title: title) else { return filtered }
            filtered.allowed = true
            filtered.title = title
            filtered.names = (event.attendees ?? []).compactMap { $0.name }
            if let url = event.url, let id = key(url) { filtered.meetings.insert(id) }
            for text in [event.location, event.notes].compactMap({ $0 }) {
                let range = NSRange(text.startIndex..., in: text)
                for match in detector?.matches(in: text, range: range) ?? [] {
                    if let url = match.url, let id = key(url) { filtered.meetings.insert(id) }
                }
            }
            return filtered
        }
    }
}
