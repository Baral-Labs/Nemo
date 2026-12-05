import AppKit
@preconcurrency import EventKit
import OSLog
import NemoCore

/// Menu bar settings for the next meeting, stored under their own keys.
enum NextMeetingSettings {
    static let showKey = "nemo.menuBar.showNextMeeting"
    static let windowKey = "nemo.menuBar.meetingWindowMinutes"
    static let alwaysKey = "nemo.menuBar.meetingAlwaysShowToday"
    static let onlyLinksKey = "nemo.menuBar.meetingOnlyWithLinks"
    static let titleLimitKey = "nemo.menuBar.meetingTitleLimit"

    static var hasCalendarAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    /// On by default only when Calendar access was already granted, so this never prompts by itself.
    static var show: Bool {
        get { UserDefaults.standard.object(forKey: showKey) as? Bool ?? hasCalendarAccess }
        set { UserDefaults.standard.set(newValue, forKey: showKey) }
    }

    static var options: NextMeetingOptions {
        let defaults = UserDefaults.standard
        let window = defaults.object(forKey: windowKey) as? Int ?? 60
        let limit = defaults.object(forKey: titleLimitKey) as? Int ?? 16
        return NextMeetingOptions(windowMinutes: window, alwaysShowToday: defaults.bool(forKey: alwaysKey),
                                  onlyWithLinks: defaults.bool(forKey: onlyLinksKey), titleLimit: min(max(limit, 6), 20))
    }
}

/// Finds today's next meeting from EventKit (only when Calendar access is already granted) for the status item.
@MainActor
final class NextMeetingService: StatusContributor {
    static let shared = NextMeetingService()

    private var events: [EventCandidate] = []
    /// IDs of `events` with a meeting link, found once per fetch (off the main thread) rather than on every selection.
    private var linkedIDs: Set<String> = []
    private var fetching = false
    private var refreshTimer: Timer?
    private var wakeObserver: (any NSObjectProtocol)?
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "NextMeeting")

    func start() {
        AgendaStore.shared.onChange { [weak self] in self?.refresh() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    /// Reloads today's events and reschedules the next refresh.
    func refresh() {
        defer { scheduleRefresh() }
        guard NextMeetingSettings.show, NextMeetingSettings.hasCalendarAccess else {
            events = []
            linkedIDs = []
            StatusItemCoordinator.shared.update()
            return
        }
        guard !fetching else { return }
        fetching = true
        let store = AgendaStore.shared.store
        Task {
            let loaded = await Task.detached(priority: .utility) { () -> ([EventCandidate], Set<String>) in
                let events = Self.fetch(store: store)
                return (events, Set(events.filter { $0.meetingLink != nil }.map(\.id)))
            }.value
            (events, linkedIDs) = loaded
            fetching = false
            StatusItemCoordinator.shared.update()
            scheduleRefresh()
        }
    }

    /// The text changes once a minute, so refresh when the shown countdown will next change (at most 60 s away).
    private func scheduleRefresh() {
        refreshTimer?.invalidate()
        let now = Date.now
        var delay: TimeInterval = 60
        if let meeting = select(now: now, options: NextMeetingSettings.options), !meeting.isInProgress {
            let until = meeting.secondsUntilStart(at: now)
            let minutes = (until / 60).rounded(.up)
            delay = min(60, max(1, until - (minutes - 1) * 60 + 0.2))
        }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = min(1, delay / 4)
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private nonisolated static func fetch(store: EKEventStore) -> [EventCandidate] {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: .now)
        guard let end = calendar.date(byAdding: .day, value: 2, to: day) else { return [] }
        let predicate = store.predicateForEvents(withStart: day, end: end, calendars: nil)
        return store.events(matching: predicate).map { event in
            let attendees = (event.attendees ?? []).compactMap { participant in
                participant.name ?? participant.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
            }
            let declined = (event.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined }
            return EventCandidate(
                id: "\(event.eventIdentifier ?? event.calendarItemIdentifier)@\(Int(event.startDate.timeIntervalSince1970))",
                eventID: event.eventIdentifier ?? event.calendarItemIdentifier,
                title: event.title ?? "",
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                calendar: event.calendar?.title ?? "",
                location: event.location ?? "",
                notes: event.notes ?? "",
                url: event.url?.absoluteString,
                attendees: attendees,
                isDeclined: declined,
                isCancelled: event.status == .canceled
            )
        }
    }

    // MARK: StatusContributor

    func contribute(to inputs: inout StatusInputs, now: Date) {
        guard NextMeetingSettings.show else { return }
        let options = NextMeetingSettings.options
        guard let meeting = select(now: now, options: options) else { return }
        inputs.meetingText = MeetingStatusText.text(for: meeting, now: now, titleLimit: options.titleLimit)
    }

    /// `NextMeetingSelector.select`, using the cached link check for "only meetings with links".
    private func select(now: Date, options: NextMeetingOptions) -> NextMeeting? {
        var options = options
        let pool = options.onlyWithLinks ? events.filter { linkedIDs.contains($0.id) } : events
        options.onlyWithLinks = false
        return NextMeetingSelector.select(from: pool, now: now, options: options)
    }

    func menuItems(now: Date) -> [NSMenuItem] {
        guard NextMeetingSettings.show else { return [] }
        var options = NextMeetingSettings.options
        options.alwaysShowToday = true
        guard let meeting = select(now: now, options: options) else { return [] }
        let event = meeting.event
        let times = "\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))"
        var items = [NSMenuItem.sectionHeader(meeting.isInProgress ? "Now" : "Next Meeting")]
        let title = NSMenuItem(title: MeetingStatusText.shorten(event.title, to: 40), action: nil, keyEquivalent: "")
        title.isEnabled = false
        items.append(title)
        var detail = times
        if !meeting.isInProgress { detail += " · in \(MeetingStatusText.countdown(meeting.secondsUntilStart(at: now)))" }
        if !event.location.isEmpty { detail += " · " + MeetingStatusText.shorten(event.location.replacingOccurrences(of: "\n", with: " "), to: 30) }
        let info = NSMenuItem(title: detail, action: nil, keyEquivalent: "")
        info.isEnabled = false
        items.append(info)
        if let link = event.meetingLink {
            let service = MeetingLink.serviceName(link)
            items.append(ClosureMenuItem(title: "Join \(service)", symbol: "video.fill") { NSWorkspace.shared.open(link) })
        }
        items.append(ClosureMenuItem(title: "Open in Calendar", symbol: "calendar") {
            if let url = URL(string: AgendaLinks.event(event.eventID)) { NSWorkspace.shared.open(url) }
        })
        return items
    }
}
