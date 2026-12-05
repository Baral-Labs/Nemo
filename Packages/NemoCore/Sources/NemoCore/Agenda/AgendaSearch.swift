import Foundation

/// A calendar event occurrence loaded from the platform calendar store.
public struct EventCandidate: Sendable, Hashable {
    /// Unique per occurrence (recurring events share the store identifier, so the start date is part of it).
    public var id: String
    /// The store's event identifier, used to open the event.
    public var eventID: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var calendar: String
    /// Calendar color as `#RRGGBB`.
    public var calendarColor: String?
    public var location: String
    public var notes: String
    public var url: String?
    public var attendees: [String]
    public var organizer: String?
    /// The current user declined the invitation.
    public var isDeclined: Bool
    public var isCancelled: Bool

    public init(
        id: String,
        eventID: String? = nil,
        title: String,
        start: Date,
        end: Date,
        isAllDay: Bool = false,
        calendar: String = "",
        calendarColor: String? = nil,
        location: String = "",
        notes: String = "",
        url: String? = nil,
        attendees: [String] = [],
        organizer: String? = nil,
        isDeclined: Bool = false,
        isCancelled: Bool = false
    ) {
        self.id = id
        self.eventID = eventID ?? id
        self.title = title.isEmpty ? "New Event" : title
        self.start = start
        self.end = max(end, start)
        self.isAllDay = isAllDay
        self.calendar = calendar
        self.calendarColor = calendarColor
        self.location = location
        self.notes = notes
        self.url = url?.isEmpty == true ? nil : url
        self.attendees = attendees
        self.organizer = organizer
        self.isDeclined = isDeclined
        self.isCancelled = isCancelled
    }

    /// A video-call link found in the event's URL, location or notes.
    public var meetingLink: URL? {
        MeetingLink.find(in: [url ?? "", location, notes])
    }

    public func isOngoing(at now: Date) -> Bool { start <= now && now < end }

    /// List row: title, with the start time (or "All day") as the accessory.
    public func searchItem(calendar: Calendar = .current, locale: Locale = .current) -> SearchItem {
        let time: String
        if isAllDay {
            time = "All day"
        } else {
            time = AgendaDateFormatters.shared.formatter(nil, calendar: calendar, locale: locale).string(from: start)
        }
        return SearchItem(
            stableKey: "event:\(id)",
            title: title,
            subtitle: [location, self.calendar].first { !$0.isEmpty },
            subtype: .event,
            target: .url(AgendaLinks.event(eventID)),
            accessory: time
        )
    }
}

/// A reminder loaded from the platform reminders store.
public struct ReminderCandidate: Sendable, Hashable {
    public var id: String
    public var title: String
    public var list: String
    /// List color as `#RRGGBB`.
    public var listColor: String?
    public var due: Date?
    /// Whether `due` carries a time of day rather than just a date.
    public var dueHasTime: Bool
    /// iCalendar priority: 0 none, 1–4 high, 5 medium, 6–9 low.
    public var priority: Int
    public var notes: String
    public var url: String?
    public var isCompleted: Bool

    public init(
        id: String,
        title: String,
        list: String = "",
        listColor: String? = nil,
        due: Date? = nil,
        dueHasTime: Bool = false,
        priority: Int = 0,
        notes: String = "",
        url: String? = nil,
        isCompleted: Bool = false
    ) {
        self.id = id
        self.title = title.isEmpty ? "New Reminder" : title
        self.list = list
        self.listColor = listColor
        self.due = due
        self.dueHasTime = dueHasTime
        self.priority = priority
        self.notes = notes
        self.url = url?.isEmpty == true ? nil : url
        self.isCompleted = isCompleted
    }

    public var priorityLevel: ReminderPriority { ReminderPriority(iCalendar: priority) }

    /// Overdue when due before `now`; date-only reminders are overdue from the next day.
    public func isOverdue(at now: Date, calendar: Calendar = .current) -> Bool {
        guard let due, !isCompleted else { return false }
        return dueHasTime ? due < now : calendar.startOfDay(for: due) < calendar.startOfDay(for: now)
    }

    /// List row: priority marks and title, with the due day as the accessory.
    public func searchItem(now: Date, calendar: Calendar = .current, locale: Locale = .current) -> SearchItem {
        let marks = priorityLevel.marks
        return SearchItem(
            stableKey: "reminder:\(id)",
            title: marks.isEmpty ? title : "\(marks) \(title)",
            subtitle: list.isEmpty ? nil : list,
            subtype: .reminder,
            target: .url(AgendaLinks.reminder(id)),
            accessory: due.map { AgendaSearch.shortDay($0, now: now, calendar: calendar, locale: locale) }
        )
    }
}

public enum ReminderPriority: Int, Sendable, CaseIterable {
    case none = 0, low = 9, medium = 5, high = 1

    public init(iCalendar value: Int) {
        switch value {
        case 1...4: self = .high
        case 5: self = .medium
        case 6...9: self = .low
        default: self = .none
        }
    }

    public var title: String {
        switch self {
        case .none: "None"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }

    /// Reminders' own notation: `!` low, `!!` medium, `!!!` high.
    public var marks: String {
        switch self {
        case .none: ""
        case .low: "!"
        case .medium: "!!"
        case .high: "!!!"
        }
    }
}

/// A titled group of agenda results.
public struct AgendaSection<Element: Sendable>: Sendable {
    public var title: String
    public var items: [Element]
}

/// Platform-independent calendar and reminder search, grouping and formatting.
public enum AgendaSearch {
    // MARK: Events

    /// Events matching every term in the title, location, notes, calendar or attendees.
    /// Ongoing and upcoming events come first by start time, then past events, most recent first.
    public static func events(_ events: [EventCandidate], query: String, now: Date) -> [EventCandidate] {
        let terms = terms(query)
        let matching = terms.isEmpty ? events : events.filter { event in
            let text = fold(([event.title, event.location, event.notes, event.calendar, event.organizer ?? ""] + event.attendees)
                .joined(separator: " "))
            return terms.allSatisfy(text.contains)
        }
        let upcoming = matching.filter { $0.end > now }.sorted(by: chronological)
        let past = matching.filter { $0.end <= now }.sorted { chronological($1, $0) }
        return upcoming + past
    }

    /// Groups ordered events by day ("Today", "Tomorrow", "Monday, October 6"); past events go under "Earlier".
    public static func eventSections(_ events: [EventCandidate], now: Date, calendar: Calendar = .current, locale: Locale = .current) -> [AgendaSection<EventCandidate>] {
        var sections: [AgendaSection<EventCandidate>] = []
        var earlier: [EventCandidate] = []
        for event in events {
            if event.end <= now {
                earlier.append(event)
                continue
            }
            // Ongoing multi-day events belong to today.
            let day = max(event.start, calendar.startOfDay(for: now))
            let title = dayTitle(day, now: now, calendar: calendar, locale: locale)
            if sections.last?.title == title {
                sections[sections.count - 1].items.append(event)
            } else {
                sections.append(AgendaSection(title: title, items: [event]))
            }
        }
        if !earlier.isEmpty { sections.append(AgendaSection(title: "Earlier", items: earlier)) }
        return sections
    }

    /// "All day", "2:00 – 3:00 PM", or a range with dates when the event spans days.
    public static func timeRange(of event: EventCandidate, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let formatter = DateIntervalFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        // All-day events end at midnight after their last day.
        let lastDay = event.isAllDay ? (calendar.date(byAdding: .second, value: -1, to: event.end) ?? event.end) : event.end
        let sameDay = calendar.isDate(event.start, inSameDayAs: lastDay)
        if event.isAllDay {
            guard !sameDay else { return "All day" }
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            return formatter.string(from: event.start, to: lastDay)
        }
        formatter.dateStyle = sameDay ? .none : .medium
        formatter.timeStyle = .short
        return formatter.string(from: event.start, to: event.end)
    }

    // MARK: Reminders

    /// Incomplete reminders matching every term in the title, notes or list, ordered by due date
    /// (undated last), then priority, then title.
    public static func reminders(_ reminders: [ReminderCandidate], query: String) -> [ReminderCandidate] {
        let terms = terms(query)
        return reminders
            .filter { !$0.isCompleted }
            .filter { reminder in
                guard !terms.isEmpty else { return true }
                let text = fold([reminder.title, reminder.notes, reminder.list].joined(separator: " "))
                return terms.allSatisfy(text.contains)
            }
            .sorted { lhs, rhs in
                switch (lhs.due, rhs.due) {
                case let (l?, r?) where l != r: return l < r
                case (.some, nil): return true
                case (nil, .some): return false
                default:
                    let lp = priorityRank(lhs), rp = priorityRank(rhs)
                    if lp != rp { return lp < rp }
                    let lt = fold(lhs.title), rt = fold(rhs.title)
                    return lt != rt ? lt < rt : lhs.id < rhs.id
                }
            }
    }

    /// Groups ordered reminders into Overdue, Today, Tomorrow, Upcoming and No Due Date.
    public static func reminderSections(_ reminders: [ReminderCandidate], now: Date, calendar: Calendar = .current) -> [AgendaSection<ReminderCandidate>] {
        let order = ["Overdue", "Today", "Tomorrow", "Upcoming", "No Due Date"]
        var groups: [String: [ReminderCandidate]] = [:]
        for reminder in reminders {
            let title: String
            if let due = reminder.due {
                if reminder.isOverdue(at: now, calendar: calendar) {
                    title = "Overdue"
                } else {
                    switch relativeDay(due, now: now, calendar: calendar) {
                    case "Today": title = "Today"
                    case "Tomorrow": title = "Tomorrow"
                    default: title = "Upcoming"
                    }
                }
            } else {
                title = "No Due Date"
            }
            groups[title, default: []].append(reminder)
        }
        return order.compactMap { title in groups[title].map { AgendaSection(title: title, items: $0) } }
    }

    /// "Today, 5:00 PM", "Tomorrow", "Mon, Oct 6, 9:00 AM".
    public static func dueText(_ due: Date, hasTime: Bool, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let day: String
        if let relative = relativeDay(due, now: now, calendar: calendar) {
            day = relative
        } else {
            let sameYear = calendar.component(.year, from: due) == calendar.component(.year, from: now)
            day = formatter(sameYear ? "EEEMMMd" : "EEEMMMdyyyy", calendar: calendar, locale: locale).string(from: due)
        }
        guard hasTime else { return day }
        let time = formatter(nil, calendar: calendar, locale: locale)
        return "\(day), \(time.string(from: due))"
    }

    /// Compact day for list rows: "Today", "Tomorrow", "Oct 20", or "May 27, 2023" in another year.
    public static func shortDay(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if let relative = relativeDay(date, now: now, calendar: calendar) { return relative }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return formatter(sameYear ? "MMMd" : "MMMdyyyy", calendar: calendar, locale: locale).string(from: date)
    }

    // MARK: Helpers

    static func dayTitle(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if let relative = relativeDay(date, now: now, calendar: calendar) { return relative }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return formatter(sameYear ? "EEEEMMMMd" : "EEEEMMMMdyyyy", calendar: calendar, locale: locale).string(from: date)
    }

    static func relativeDay(_ date: Date, now: Date, calendar: Calendar) -> String? {
        switch calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day {
        case 0: "Today"
        case 1: "Tomorrow"
        case -1: "Yesterday"
        default: nil
        }
    }

    private static func formatter(_ template: String?, calendar: Calendar, locale: Locale) -> DateFormatter {
        AgendaDateFormatters.shared.formatter(template, calendar: calendar, locale: locale)
    }

    private static func chronological(_ lhs: EventCandidate, _ rhs: EventCandidate) -> Bool {
        if lhs.start != rhs.start { return lhs.start < rhs.start }
        if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
        let l = fold(lhs.title), r = fold(rhs.title)
        return l != r ? l < r : lhs.id < rhs.id
    }

    private static func priorityRank(_ reminder: ReminderCandidate) -> Int {
        switch reminder.priorityLevel {
        case .high: 0
        case .medium: 1
        case .low: 2
        case .none: 3
        }
    }

    static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
    }

    static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

/// Detects video-call links (Zoom, Google Meet, Teams, Webex, FaceTime, …) in event text.
public enum MeetingLink {
    static let hosts = [
        "zoom.us", "zoomgov.com", "meet.google.com", "teams.microsoft.com", "teams.live.com",
        "webex.com", "facetime.apple.com", "whereby.com", "meet.jit.si", "chime.aws", "gotomeeting.com", "bluejeans.com",
    ]

    /// Slack hosts are only meetings for huddle links (`app.slack.com/huddle/…`, `slack.com/huddle/…`).
    private static func isSlackHuddle(host: String, path: String) -> Bool {
        (host == "slack.com" || host.hasSuffix(".slack.com")) && (path == "/huddle" || path.hasPrefix("/huddle/"))
    }

    /// Web links, plus Zoom's own app links. Anything else (`file:`, `smb:`, `ssh:`, …) is never a meeting,
    /// whatever its host, because "Join" opens it in one click.
    static let schemes: Set<String> = ["https", "http", "zoommtg", "zoomus"]

    // NSDataDetector is immutable once made and documented as safe to share between threads.
    nonisolated(unsafe) private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// The first meeting link in `texts`, in order.
    public static func find(in texts: [String]) -> URL? {
        guard let detector else { return nil }
        for text in texts where !text.isEmpty {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let url = match.url, isMeeting(url) { return url }
            }
        }
        return nil
    }

    public static func isMeeting(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), schemes.contains(scheme),
              let host = url.host()?.lowercased() else { return false }
        if isSlackHuddle(host: host, path: url.path.lowercased()) { return true }
        return hosts.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    /// "Zoom", "Google Meet", … for a meeting link.
    public static func serviceName(_ url: URL) -> String {
        let host = url.host()?.lowercased() ?? ""
        if host.contains("zoom") { return "Zoom" }
        if host.contains("meet.google") { return "Google Meet" }
        if host.contains("teams") { return "Microsoft Teams" }
        if host.contains("webex") { return "Webex" }
        if host.contains("facetime") { return "FaceTime" }
        if host.hasSuffix("slack.com") { return "Slack Huddle" }
        return "Meeting"
    }
}

/// A reminder typed in natural language: "Call mom tomorrow at 5pm !! #Family".
public struct ReminderDraft: Sendable, Hashable {
    public var title: String
    public var due: Date?
    public var dueHasTime: Bool
    public var priority: ReminderPriority
    /// List name typed after `#`, matched against the user's lists by the platform layer.
    public var listHint: String?

    /// Parses `text`: the first date phrase becomes the due date, `!`/`!!`/`!!!` the priority, `#word` the list.
    public static func parse(_ text: String, now: Date = .now, calendar: Calendar = .current) -> ReminderDraft {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var priority = ReminderPriority.none
        var listHint: String?
        words.removeAll { word in
            if word.count <= 3, word.allSatisfy({ $0 == "!" }) {
                priority = [.low, .medium, .high][word.count - 1]
                return true
            }
            if word.count > 1, word.hasPrefix("#") {
                listHint = String(word.dropFirst())
                return true
            }
            return false
        }
        var remaining = words.joined(separator: " ")
        var due: Date?
        var hasTime = false
        // The detector resolves phrases against the system clock and time zone.
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
            if let match = detector.firstMatch(in: remaining, range: NSRange(remaining.startIndex..., in: remaining)),
               let date = match.date, let range = Range(match.range, in: remaining) {
                let phrase = remaining[range].lowercased()
                hasTime = phrase.contains(where: \.isNumber) && phrase.range(of: #"\d\s*(am|pm|:\d)|\bat\s+\d"#, options: .regularExpression) != nil
                    || ["noon", "midnight", "morning", "afternoon", "evening", "tonight"].contains { phrase.contains($0) }
                due = hasTime ? date : calendar.startOfDay(for: date)
                let before = remaining[..<range.lowerBound], after = remaining[range.upperBound...]
                remaining = stripDanglingPreposition(String(before)) + " " + after
            }
        }
        let title = remaining.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return ReminderDraft(title: title, due: due, dueHasTime: hasTime, priority: priority, listHint: listHint)
    }

    /// Removes a trailing preposition left before the date phrase ("pay rent on" → "pay rent").
    private static func stripDanglingPreposition(_ text: String) -> String {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let prepositions: Set<String> = ["on", "at", "by", "for", "due", "in"]
        while words.count > 1, let last = words.last, prepositions.contains(last.lowercased()) { words.removeLast() }
        return words.joined(separator: " ")
    }
}

/// URLs that open events and reminders in the system apps.
public enum AgendaLinks {
    public static func event(_ eventID: String) -> String {
        "ical://ekevent/\(eventID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? eventID)?method=show&options=more"
    }

    public static func reminder(_ id: String) -> String {
        "x-apple-reminderkit://REMCDReminder/\(id)"
    }
}

/// Converts between platform colors and `#RRGGBB`.
public enum HexColor {
    public static func string(red: Double, green: Double, blue: Double) -> String {
        func byte(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    public static func components(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }
}

/// Shared formatters for agenda rows, which are built for every event and reminder on each keystroke.
/// Formatters are configured once and never mutated afterwards; formatting itself is thread-safe.
final class AgendaDateFormatters: @unchecked Sendable {
    static let shared = AgendaDateFormatters()

    private let lock = NSLock()
    private var cache: [String: DateFormatter] = [:]

    /// `template` is a localized date-format template; nil gives a short time ("2:00 PM").
    func formatter(_ template: String?, calendar: Calendar, locale: Locale) -> DateFormatter {
        let key = [template ?? "time.short", locale.identifier, calendar.timeZone.identifier, "\(calendar.identifier)"].joined(separator: "|")
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[key] { return cached }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        if let template {
            formatter.setLocalizedDateFormatFromTemplate(template)
        } else {
            formatter.dateStyle = .none
            formatter.timeStyle = .short
        }
        if cache.count >= 64 { cache.removeAll() }
        cache[key] = formatter
        return formatter
    }
}
