import Foundation
import Testing
@testable import NemoCore

@Suite struct AgendaSearchTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()
    let locale = Locale(identifier: "en_US")

    /// Saturday, October 4, 2025 at 12:00 New York time.
    var now: Date { date(2025, 10, 4, 12) }

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// Formatters use narrow no-break spaces before AM/PM.
    func plain(_ text: String?) -> String? {
        text?.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    // MARK: Events

    var events: [EventCandidate] {
        [
            EventCandidate(id: "past", title: "Retro", start: date(2025, 10, 3, 9), end: date(2025, 10, 3, 10), calendar: "Work"),
            EventCandidate(id: "older", title: "Kickoff", start: date(2025, 9, 1, 9), end: date(2025, 9, 1, 10), calendar: "Work"),
            EventCandidate(id: "ongoing", title: "Standup", start: date(2025, 10, 4, 11, 30), end: date(2025, 10, 4, 12, 30),
                           calendar: "Work", notes: "Join https://acme.zoom.us/j/123"),
            EventCandidate(id: "later", title: "Dinner with Ada", start: date(2025, 10, 4, 19), end: date(2025, 10, 4, 21),
                           calendar: "Home", location: "Café Zoë"),
            EventCandidate(id: "allday", title: "Holiday", start: date(2025, 10, 4), end: date(2025, 10, 5), isAllDay: true, calendar: "Home"),
            EventCandidate(id: "tomorrow", title: "Brunch", start: date(2025, 10, 5, 10), end: date(2025, 10, 5, 11), calendar: "Home",
                           attendees: ["Grace Hopper"]),
            EventCandidate(id: "nextweek", title: "Review", start: date(2025, 10, 8, 14), end: date(2025, 10, 8, 15), calendar: "Work"),
        ]
    }

    @Test func upcomingChronologicallyThenPastMostRecentFirst() {
        let ids = AgendaSearch.events(events, query: "", now: now).map(\.id)
        #expect(ids == ["allday", "ongoing", "later", "tomorrow", "nextweek", "past", "older"])
    }

    @Test func eventSearchMatchesEveryTermAcrossFields() {
        #expect(AgendaSearch.events(events, query: "zoe", now: now).map(\.id) == ["later"])
        #expect(AgendaSearch.events(events, query: "grace", now: now).map(\.id) == ["tomorrow"])
        #expect(AgendaSearch.events(events, query: "work re", now: now).map(\.id) == ["nextweek", "past"])
        #expect(AgendaSearch.events(events, query: "nothing", now: now).isEmpty)
    }

    @Test func eventSectionsGroupByDay() {
        let ordered = AgendaSearch.events(events, query: "", now: now)
        let sections = AgendaSearch.eventSections(ordered, now: now, calendar: calendar, locale: locale)
        #expect(sections.map(\.title) == ["Today", "Tomorrow", "Wednesday, October 8", "Earlier"])
        #expect(sections[0].items.map(\.id) == ["allday", "ongoing", "later"])
        #expect(sections[3].items.map(\.id) == ["past", "older"])
    }

    @Test func ongoingMultiDayEventIsToday() {
        let trip = EventCandidate(id: "trip", title: "Trip", start: date(2025, 10, 2), end: date(2025, 10, 7), isAllDay: true)
        let sections = AgendaSearch.eventSections([trip], now: now, calendar: calendar, locale: locale)
        #expect(sections.map(\.title) == ["Today"])
    }

    @Test func timeRanges() {
        let byID = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0) })
        #expect(AgendaSearch.timeRange(of: byID["allday"]!, calendar: calendar, locale: locale) == "All day")
        let later = AgendaSearch.timeRange(of: byID["later"]!, calendar: calendar, locale: locale)
        #expect(later.contains("7:00") && later.contains("9:00") && later.contains("PM"))
        let trip = EventCandidate(id: "trip", title: "Trip", start: date(2025, 10, 2), end: date(2025, 10, 7), isAllDay: true)
        let tripRange = AgendaSearch.timeRange(of: trip, calendar: calendar, locale: locale)
        #expect(tripRange.contains("Oct 2") && tripRange.contains("6"))
    }

    @Test func meetingLinks() {
        let byID = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0) })
        let link = byID["ongoing"]!.meetingLink
        #expect(link?.absoluteString == "https://acme.zoom.us/j/123")
        #expect(link.map(MeetingLink.serviceName) == "Zoom")
        #expect(byID["later"]!.meetingLink == nil)
        let meet = EventCandidate(id: "m", title: "Sync", start: now, end: now, url: "https://meet.google.com/abc-defg-hij")
        #expect(meet.meetingLink.map(MeetingLink.serviceName) == "Google Meet")
        let notMeeting = EventCandidate(id: "n", title: "x", start: now, end: now, notes: "see https://example.com/zoom.us")
        #expect(notMeeting.meetingLink == nil)
        #expect(byID["ongoing"]!.isOngoing(at: now))
    }

    @Test func meetingLinksMustBeWebOrMeetingAppLinks() {
        for unsafe in ["file://zoom.us/Applications/Calculator.app", "smb://zoom.us/share", "ssh://meet.google.com", "vnc://zoom.us"] {
            #expect(!MeetingLink.isMeeting(URL(string: unsafe)!), "\(unsafe)")
        }
        #expect(MeetingLink.isMeeting(URL(string: "zoommtg://zoom.us/join?confno=123")!))
        let hostile = EventCandidate(id: "h", title: "x", start: now, end: now, notes: "Join: file://zoom.us/Users/Shared/x.app")
        #expect(hostile.meetingLink == nil)
    }

    @Test func eventSearchItem() {
        let item = events[3].searchItem(calendar: calendar, locale: locale)
        #expect(item.stableKey == "event:later")
        #expect(item.subtype == .event)
        #expect(item.subtitle == "Café Zoë")
        #expect(plain(item.accessory) == "7:00 PM")
        #expect(events[4].searchItem(calendar: calendar, locale: locale).accessory == "All day")
        #expect(AgendaLinks.event("ABC:123/4") == "ical://ekevent/ABC:123%2F4?method=show&options=more")
    }

    // MARK: Reminders

    var reminders: [ReminderCandidate] {
        [
            ReminderCandidate(id: "undated-low", title: "Read book", list: "Personal", priority: 9),
            ReminderCandidate(id: "undated-high", title: "File taxes", list: "Personal", priority: 1),
            ReminderCandidate(id: "overdue", title: "Pay rent", list: "Home", due: date(2025, 10, 1)),
            ReminderCandidate(id: "today-time", title: "Call mom", list: "Family", due: date(2025, 10, 4, 17), dueHasTime: true),
            ReminderCandidate(id: "today-date", title: "Water plants", list: "Home", due: date(2025, 10, 4)),
            ReminderCandidate(id: "past-time", title: "Take pills", list: "Health", due: date(2025, 10, 4, 9), dueHasTime: true),
            ReminderCandidate(id: "tomorrow", title: "Buy milk", list: "Groceries", due: date(2025, 10, 5)),
            ReminderCandidate(id: "later", title: "Dentist", list: "Health", due: date(2025, 10, 20, 9), dueHasTime: true, notes: "bring forms"),
            ReminderCandidate(id: "done", title: "Old task", due: date(2025, 9, 1), isCompleted: true),
        ]
    }

    @Test func remindersSortByDueThenPriority() {
        let ids = AgendaSearch.reminders(reminders, query: "").map(\.id)
        #expect(ids == ["overdue", "today-date", "past-time", "today-time", "tomorrow", "later", "undated-high", "undated-low"])
    }

    @Test func reminderSearchMatchesTitleNotesAndList() {
        #expect(AgendaSearch.reminders(reminders, query: "forms").map(\.id) == ["later"])
        #expect(AgendaSearch.reminders(reminders, query: "home").map(\.id) == ["overdue", "today-date"])
        #expect(AgendaSearch.reminders(reminders, query: "old").isEmpty)
    }

    @Test func reminderSections() {
        let ordered = AgendaSearch.reminders(reminders, query: "")
        let sections = AgendaSearch.reminderSections(ordered, now: now, calendar: calendar)
        #expect(sections.map(\.title) == ["Overdue", "Today", "Tomorrow", "Upcoming", "No Due Date"])
        // Timed reminders earlier today are overdue; date-only reminders for today are not.
        #expect(sections[0].items.map(\.id) == ["overdue", "past-time"])
        #expect(sections[1].items.map(\.id) == ["today-date", "today-time"])
    }

    @Test func reminderSearchItem() {
        let item = reminders[3].searchItem(now: now, calendar: calendar, locale: locale)
        #expect(item.stableKey == "reminder:today-time")
        #expect(item.title == "Call mom")
        #expect(item.accessory == "Today")
        #expect(plain(AgendaSearch.dueText(reminders[3].due!, hasTime: true, now: now, calendar: calendar, locale: locale)) == "Today, 5:00 PM")
        #expect(reminders[1].searchItem(now: now, calendar: calendar, locale: locale).title == "!!! File taxes")
        #expect(reminders[6].searchItem(now: now, calendar: calendar, locale: locale).accessory == "Tomorrow")
        #expect(reminders[7].searchItem(now: now, calendar: calendar, locale: locale).accessory == "Oct 20")
        #expect(plain(AgendaSearch.dueText(reminders[7].due!, hasTime: true, now: now, calendar: calendar, locale: locale)) == "Mon, Oct 20, 9:00 AM")
        #expect(AgendaSearch.shortDay(date(2023, 5, 27), now: now, calendar: calendar, locale: locale) == "May 27, 2023")
    }

    @Test func priorityLevels() {
        #expect(ReminderPriority(iCalendar: 0) == .none)
        #expect(ReminderPriority(iCalendar: 3) == .high)
        #expect(ReminderPriority(iCalendar: 5) == .medium)
        #expect(ReminderPriority(iCalendar: 7) == .low)
    }

    // MARK: Drafts

    /// Date phrases resolve in the system time zone.
    let local = Calendar.current

    @Test func draftParsesPriorityAndList() {
        let draft = ReminderDraft.parse("Buy milk !! #Groceries", now: now, calendar: calendar)
        #expect(draft.title == "Buy milk")
        #expect(draft.priority == .medium)
        #expect(draft.listHint == "Groceries")
        #expect(draft.due == nil)
    }

    @Test func draftParsesDateWithTime() {
        let draft = ReminderDraft.parse("Call mom tomorrow at 5pm", calendar: local)
        #expect(draft.title == "Call mom")
        #expect(draft.dueHasTime)
        if let due = draft.due {
            #expect(local.component(.hour, from: due) == 17)
            #expect(local.component(.minute, from: due) == 0)
        } else {
            Issue.record("expected a due date")
        }
    }

    @Test func draftParsesDateOnly() {
        let draft = ReminderDraft.parse("pay rent on friday", calendar: local)
        #expect(draft.title == "pay rent")
        #expect(!draft.dueHasTime)
        if let due = draft.due {
            #expect(local.component(.hour, from: due) == 0)
            #expect(local.component(.weekday, from: due) == 6)
        } else {
            Issue.record("expected a due date")
        }
    }

    @Test func draftWithoutDateKeepsText() {
        let draft = ReminderDraft.parse("  water   the plants ", now: now, calendar: calendar)
        #expect(draft.title == "water the plants")
        #expect(draft.due == nil)
        #expect(draft.priority == .none)
    }

    @Test func hexColors() {
        #expect(HexColor.string(red: 1, green: 0.5, blue: 0) == "#FF8000")
        let components = HexColor.components("#FF8000")
        #expect(components?.red == 1 && components?.blue == 0)
        #expect(HexColor.components("nope") == nil)
    }
}
