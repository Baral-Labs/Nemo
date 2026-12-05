import AppKit
import SwiftUI
@preconcurrency import EventKit
import NemoCore

/// Calendar scope: events from 90 days back to a year ahead, cached until the store changes or the day rolls over.
/// An empty query shows the next seven days.
@MainActor
final class CalendarScopeProvider: ScopeProvider {
    let scope = SearchScope.calendar

    private var events: [String: EventCandidate] = [:]
    private var cache: (day: Date, events: [EventCandidate])?
    /// Bumped when the store changes, so a fetch that started before the change isn't cached.
    private var generation = 0
    private var loading: (generation: Int, day: Date, task: Task<[EventCandidate], Never>)?
    private static let upcomingDays = 7

    init() {
        AgendaStore.shared.onChange { [weak self] in self?.invalidate() }
    }

    private func invalidate() {
        cache = nil
        loading = nil
        generation += 1
    }

    func search(_ query: String) async -> [ResultSection] {
        guard await AgendaStore.shared.ensureAccess(to: .event) else {
            return [ResultSection("Calendar", items: [AgendaStore.accessItem(for: .event)])]
        }
        let all = await loadAll()
        guard !Task.isCancelled else { return [] }
        let now = Date.now
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        var matches = AgendaSearch.events(all, query: trimmed, now: now)
        if trimmed.isEmpty {
            let horizon = Calendar.current.date(byAdding: .day, value: Self.upcomingDays, to: Calendar.current.startOfDay(for: now)) ?? now
            matches = matches.filter { $0.end > now && $0.start < horizon }
        }
        matches = Array(matches.prefix(100))
        events = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return AgendaSearch.eventSections(matches, now: now).map { section in
            ResultSection(section.title, items: section.items.map { event in
                let item = event.searchItem()
                AgendaColors.shared.set(event.calendarColor, for: item.stableKey)
                return item
            })
        }
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let event = event(for: item) else { return [] }
        var actions: [LauncherAction] = []
        if let link = event.meetingLink {
            actions.append(LauncherAction(id: "join", title: "Join \(MeetingLink.serviceName(link))", symbol: "video", shortcut: "⌘J") {
                context.open(link.absoluteString)
            })
            actions.append(LauncherAction(id: "copyMeetingLink", title: "Copy Meeting Link", symbol: "link", shortcut: "⇧⌘J") {
                context.copy(link.absoluteString)
            })
        }
        if !event.location.isEmpty {
            actions.append(LauncherAction(id: "map", title: "Show Location in Maps", symbol: "map", shortcut: "⌘M") {
                context.open(ContactLinks.map(event.location))
            })
        }
        if let url = event.url, event.meetingLink?.absoluteString != url {
            actions.append(LauncherAction(id: "openURL", title: "Open Event URL", symbol: "safari", shortcut: "⌘O") {
                context.open(ContactLinks.web(url))
            })
        }
        actions.append(LauncherAction(id: "copyDetails", title: "Copy Event Details", symbol: "doc.on.doc", shortcut: "⇧⌘C") {
            context.copy(Self.summary(of: event))
        })
        return actions
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        guard let event = event(for: item) else { return nil }
        return AnyView(EventDetailView(event: event, context: context))
    }

    private func event(for item: SearchItem) -> EventCandidate? {
        guard item.stableKey.hasPrefix("event:") else { return nil }
        return events[String(item.stableKey.dropFirst("event:".count))]
    }

    static func summary(of event: EventCandidate) -> String {
        let day = event.start.formatted(date: .complete, time: .omitted)
        var lines = [event.title, "\(day), \(AgendaSearch.timeRange(of: event))"]
        if !event.location.isEmpty { lines.append(event.location) }
        if let link = event.meetingLink { lines.append(link.absoluteString) }
        return lines.joined(separator: "\n")
    }

    // MARK: Loading

    private func loadAll() async -> [EventCandidate] {
        let today = Calendar.current.startOfDay(for: .now)
        if let cache, cache.day == today { return cache.events }
        if let loading, loading.generation == generation, loading.day == today { return await loading.task.value }
        let store = AgendaStore.shared.store
        let started = ContinuousClock.now
        let current = generation
        let task = Task.detached(priority: .userInitiated) { Self.fetch(store: store, around: today) }
        loading = (current, today, task)
        let loaded = await task.value
        AgendaStore.shared.logger.info("Loaded \(loaded.count) events in \(ContinuousClock.now - started)")
        if generation == current {
            cache = (today, loaded)
            loading = nil
        }
        return loaded
    }

    private nonisolated static func fetch(store: EKEventStore, around today: Date) -> [EventCandidate] {
        let calendar = Calendar.current
        guard let start = calendar.date(byAdding: .day, value: -90, to: today),
              let end = calendar.date(byAdding: .day, value: 365, to: today) else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map { event in
            let attendees = (event.attendees ?? []).compactMap { participant in
                participant.name ?? participant.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
            }
            let organizer = event.organizer.flatMap { $0.name ?? $0.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") }
            return EventCandidate(
                id: "\(event.eventIdentifier ?? event.calendarItemIdentifier)@\(Int(event.startDate.timeIntervalSince1970))",
                eventID: event.eventIdentifier ?? event.calendarItemIdentifier,
                title: event.title ?? "",
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                calendar: event.calendar?.title ?? "",
                calendarColor: AgendaStore.hex(event.calendar?.cgColor),
                location: event.location ?? "",
                notes: event.notes ?? "",
                url: event.url?.absoluteString,
                attendees: attendees,
                organizer: organizer
            )
        }
    }
}

struct EventDetailView: View {
    let event: EventCandidate
    let context: ScopeActionContext

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if let link = event.meetingLink {
                    Button {
                        context.open(link.absoluteString)
                    } label: {
                        Label("Join \(MeetingLink.serviceName(link))", systemImage: "video.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                }
                Divider()
                if !event.location.isEmpty {
                    DetailRow(label: "location", value: event.location, symbol: "mappin.and.ellipse",
                              link: event.location.contains("://") ? nil : ContactLinks.map(event.location), context: context)
                }
                if let url = event.url {
                    DetailRow(label: "url", value: url, symbol: "link", link: ContactLinks.web(url), context: context)
                }
                if let organizer = event.organizer {
                    DetailRow(label: "organizer", value: organizer, symbol: "person", context: context)
                }
                if !event.attendees.isEmpty {
                    DetailRow(label: "\(event.attendees.count) invitees", value: event.attendees.joined(separator: "\n"), symbol: "person.2", context: context)
                }
                if !event.notes.isEmpty {
                    DetailRow(label: "notes", value: event.notes.trimmingCharacters(in: .whitespacesAndNewlines), symbol: "note.text", context: context)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(event.title)
                .font(.system(size: 17, weight: .semibold))
                .textSelection(.enabled)
            Text(event.start.formatted(date: .complete, time: .omitted))
                .font(.system(size: 12))
            Text(AgendaSearch.timeRange(of: event))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if !event.calendar.isEmpty {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(hex: event.calendarColor))
                        .frame(width: 8, height: 8)
                    Text(event.calendar)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
