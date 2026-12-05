import Foundation
@preconcurrency import EventKit
import NemoAgent
import NemoAI

private let dateHint = "ISO 8601 local date or date-time, e.g. 2025-03-01 or 2025-03-01T14:30"

private func agendaStore(_ type: EKEntityType) async throws -> EKEventStore {
    let agenda = await MainActor.run { AgendaStore.shared }
    guard await agenda.ensureAccess(to: type) else {
        let name = type == .event ? "Calendars" : "Reminders"
        throw ToolError("Nemo doesn't have access to \(name). Allow it in System Settings › Privacy & Security › \(name).")
    }
    return agenda.store
}

private func reminderList(named name: String?, in store: EKEventStore) throws -> EKCalendar? {
    guard let name else { return nil }
    let lists = store.calendars(for: .reminder)
    if let match = lists.first(where: { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }) { return match }
    throw ToolError("No reminder list named “\(name)”. Lists: \(lists.map(\.title).joined(separator: ", ")).")
}

private func components(_ parsed: ToolDate.Parsed) -> DateComponents {
    let units: Set<Calendar.Component> = parsed.hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
    return Calendar.current.dateComponents(units, from: parsed.date)
}

struct ListRemindersTool: AgentTool {
    let name = "list_reminders"
    let title = "List Reminders"
    let description = "Lists the user's reminders from Apple Reminders. Returns incomplete reminders unless include_completed is true."
    let risk = ToolRisk.read
    var parameters: JSONValue {
        toolSchema([
            "list": stringProperty("Only this reminder list (name). Omit for all lists."),
            "due_before": stringProperty("Only reminders due before this time. \(dateHint)."),
            "include_completed": boolProperty("Include completed reminders. Default false."),
            "limit": numberProperty("Maximum reminders to return, 1–200. Default 50."),
        ])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let store = try await agendaStore(.reminder)
        let list = try reminderList(named: arguments.optionalString("list"), in: store)
        let dueBefore = try ToolDate.optional(arguments, "due_before")?.date
        let includeCompleted = arguments["include_completed"]?.bool ?? false
        let limit = arguments.clampedInt("limit", default: 50, in: 1...200)
        let calendars = list.map { [$0] }
        let predicate = includeCompleted
            ? store.predicateForReminders(in: calendars)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: dueBefore, calendars: calendars)

        let lines: [String] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                let sorted = (reminders ?? []).sorted {
                    ($0.dueDateComponents?.date ?? .distantFuture) < ($1.dueDateComponents?.date ?? .distantFuture)
                }
                let lines = sorted.prefix(limit).map { reminder -> String in
                    var parts = ["\(reminder.isCompleted ? "[x]" : "[ ]") \(reminder.title ?? "Untitled")"]
                    if let components = reminder.dueDateComponents, let due = Calendar.current.date(from: components) {
                        parts.append("due \(ToolDate.format(due, includeTime: components.hour != nil))")
                    }
                    parts.append("list: \(reminder.calendar?.title ?? "?")")
                    if reminder.priority > 0 { parts.append("priority: \(reminder.priority)") }
                    if let notes = reminder.notes, !notes.isEmpty { parts.append("notes: \(notes.prefix(200))") }
                    parts.append("id: \(reminder.calendarItemIdentifier)")
                    return "- " + parts.joined(separator: " · ")
                }
                continuation.resume(returning: lines)
            }
        }
        return lines.isEmpty ? "No matching reminders." : lines.joined(separator: "\n")
    }
}

struct CreateReminderTool: AgentTool {
    let name = "create_reminder"
    let title = "Create Reminder"
    let description = "Creates a reminder in Apple Reminders."
    let risk = ToolRisk.write
    var parameters: JSONValue {
        toolSchema([
            "title": stringProperty("What to be reminded of."),
            "due": stringProperty("When it's due. \(dateHint). A date-time also sets an alert."),
            "notes": stringProperty("Extra details."),
            "list": stringProperty("Reminder list name. Omit for the default list."),
        ], required: ["title"])
    }

    func summary(for arguments: JSONValue) -> String {
        var text = "Create reminder “\(arguments.optionalString("title") ?? "")”"
        if let due = arguments.optionalString("due") { text += " due \(due)" }
        if let list = arguments.optionalString("list") { text += " in \(list)" }
        return text
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let store = try await agendaStore(.reminder)
        let reminder = EKReminder(eventStore: store)
        reminder.title = try arguments.requiredString("title")
        reminder.notes = arguments.optionalString("notes")
        guard let list = try reminderList(named: arguments.optionalString("list"), in: store) ?? store.defaultCalendarForNewReminders() else {
            throw ToolError("There's no default reminder list.")
        }
        reminder.calendar = list
        if let due = try ToolDate.optional(arguments, "due") {
            reminder.dueDateComponents = components(due)
            if due.hasTime { reminder.addAlarm(EKAlarm(absoluteDate: due.date)) }
        }
        try store.save(reminder, commit: true)
        return "Created reminder “\(reminder.title ?? "")” in \(list.title) (id: \(reminder.calendarItemIdentifier))."
    }
}

struct CompleteReminderTool: AgentTool {
    let name = "complete_reminder"
    let title = "Complete Reminder"
    let description = "Marks a reminder as completed. Get the id from list_reminders."
    let risk = ToolRisk.write
    var parameters: JSONValue {
        toolSchema(["id": stringProperty("The reminder's id from list_reminders.")], required: ["id"])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let store = try await agendaStore(.reminder)
        let id = try arguments.requiredString("id")
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ToolError("No reminder with id \(id).")
        }
        reminder.isCompleted = true
        try store.save(reminder, commit: true)
        return "Completed “\(reminder.title ?? "")”."
    }
}

struct ListEventsTool: AgentTool {
    let name = "list_calendar_events"
    let title = "List Events"
    let description = "Lists calendar events between two times. Defaults to the next 7 days from the start of today."
    let risk = ToolRisk.read
    var parameters: JSONValue {
        toolSchema([
            "start": stringProperty("Range start. \(dateHint). Default: start of today."),
            "end": stringProperty("Range end. \(dateHint). A bare date means the end of that day. Default: start + 7 days."),
            "limit": numberProperty("Maximum events, 1–200. Default 100."),
        ])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let store = try await agendaStore(.event)
        let calendar = Calendar.current
        let start = try ToolDate.optional(arguments, "start")?.date ?? calendar.startOfDay(for: .now)
        var end = calendar.date(byAdding: .day, value: 7, to: start)!
        if let parsed = try ToolDate.optional(arguments, "end") {
            end = parsed.hasTime ? parsed.date : calendar.date(byAdding: .day, value: 1, to: parsed.date)!
        }
        guard end > start else { throw ToolError("“end” must be after “start”.") }
        let limit = arguments.clampedInt("limit", default: 100, in: 1...200)
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }
        guard !events.isEmpty else { return "No events between \(ToolDate.format(start)) and \(ToolDate.format(end))." }
        var lines = events.prefix(limit).map { event -> String in
            var parts = [event.title ?? "Untitled"]
            if event.isAllDay {
                parts.append("all day \(ToolDate.format(event.startDate, includeTime: false))")
            } else {
                parts.append("\(ToolDate.format(event.startDate)) → \(ToolDate.format(event.endDate))")
            }
            parts.append("calendar: \(event.calendar?.title ?? "?")")
            if let location = event.location, !location.isEmpty { parts.append("location: \(location)") }
            return "- " + parts.joined(separator: " · ")
        }
        if events.count > limit { lines.append("(\(events.count - limit) more not shown)") }
        return lines.joined(separator: "\n")
    }
}

struct CreateEventTool: AgentTool {
    let name = "create_calendar_event"
    let title = "Create Event"
    let description = "Adds an event to the user's calendar. A bare date for start makes an all-day event."
    let risk = ToolRisk.write
    var parameters: JSONValue {
        toolSchema([
            "title": stringProperty("Event title."),
            "start": stringProperty("Start. \(dateHint)."),
            "end": stringProperty("End. \(dateHint). Default: one hour after start, or the same day for all-day events."),
            "location": stringProperty("Where it happens."),
            "notes": stringProperty("Extra details."),
            "calendar": stringProperty("Calendar name. Omit for the default calendar."),
        ], required: ["title", "start"])
    }

    func summary(for arguments: JSONValue) -> String {
        var text = "Create event “\(arguments.optionalString("title") ?? "")” at \(arguments.optionalString("start") ?? "?")"
        if let end = arguments.optionalString("end") { text += " – \(end)" }
        if let calendar = arguments.optionalString("calendar") { text += " in \(calendar)" }
        return text
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let store = try await agendaStore(.event)
        let event = EKEvent(eventStore: store)
        event.title = try arguments.requiredString("title")
        let start = try ToolDate.required(arguments, "start")
        let end = try ToolDate.optional(arguments, "end")
        event.isAllDay = !start.hasTime
        event.startDate = start.date
        if let end {
            event.endDate = start.hasTime || end.hasTime ? end.date : end.date.addingTimeInterval(1)
        } else {
            event.endDate = start.hasTime ? start.date.addingTimeInterval(3600) : start.date
        }
        guard event.endDate >= event.startDate else { throw ToolError("“end” must be after “start”.") }
        event.location = arguments.optionalString("location")
        event.notes = arguments.optionalString("notes")
        if let name = arguments.optionalString("calendar") {
            let writable = store.calendars(for: .event).filter(\.allowsContentModifications)
            guard let match = writable.first(where: { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError("No writable calendar named “\(name)”. Calendars: \(writable.map(\.title).joined(separator: ", ")).")
            }
            event.calendar = match
        } else {
            guard let calendar = store.defaultCalendarForNewEvents else { throw ToolError("There's no default calendar.") }
            event.calendar = calendar
        }
        try store.save(event, span: .thisEvent, commit: true)
        let when = event.isAllDay ? ToolDate.format(event.startDate, includeTime: false) : ToolDate.format(event.startDate)
        return "Created “\(event.title ?? "")” on \(when) in \(event.calendar.title)."
    }
}
