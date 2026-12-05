import Foundation

public struct NextMeetingOptions: Sendable, Equatable {
    /// An upcoming meeting shows when it starts within this many minutes.
    public var windowMinutes: Int
    /// Show the next meeting today however far away it is.
    public var alwaysShowToday: Bool
    public var onlyWithLinks: Bool
    /// Longest event title in the menu bar text.
    public var titleLimit: Int

    public init(windowMinutes: Int = 60, alwaysShowToday: Bool = false, onlyWithLinks: Bool = false, titleLimit: Int = 16) {
        self.windowMinutes = windowMinutes
        self.alwaysShowToday = alwaysShowToday
        self.onlyWithLinks = onlyWithLinks
        self.titleLimit = titleLimit
    }
}

public struct NextMeeting: Sendable, Equatable {
    public var event: EventCandidate
    public var isInProgress: Bool

    public func secondsUntilStart(at now: Date) -> TimeInterval { max(0, event.start.timeIntervalSince(now)) }
}

public enum NextMeetingSelector {
    /// The meeting to show: one in progress, else the next timed event that qualifies. All-day, declined and
    /// cancelled events are never meetings.
    public static func select(from events: [EventCandidate], now: Date, options: NextMeetingOptions = .init(),
                              calendar: Calendar = .current) -> NextMeeting? {
        let candidates = events.filter { event in
            !event.isAllDay && !event.isDeclined && !event.isCancelled && event.end > now
                && (!options.onlyWithLinks || event.meetingLink != nil)
        }
        if let current = candidates.filter({ $0.start <= now }).max(by: { $0.start < $1.start }) {
            return NextMeeting(event: current, isInProgress: true)
        }
        let upcoming = candidates.filter { event in
            guard event.start > now else { return false }
            if options.alwaysShowToday, calendar.isDate(event.start, inSameDayAs: now) { return true }
            return event.start.timeIntervalSince(now) <= Double(options.windowMinutes) * 60
        }
        return upcoming.min { $0.start < $1.start }.map { NextMeeting(event: $0, isInProgress: false) }
    }
}

public enum MeetingStatusText {
    /// The widest the menu bar text may be.
    public static let maximumLength = 24

    /// "12m", "1h 5m", "<1m".
    public static func countdown(_ seconds: TimeInterval) -> String {
        if seconds <= 0 { return "now" }
        if seconds < 60 { return "<1m" }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return "\(minutes)m" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    /// "Standup · 12m" or "now · Standup", the title shortened so the whole text stays within `maximumLength`.
    public static func text(for meeting: NextMeeting, now: Date, titleLimit: Int = 16) -> String {
        let title = meeting.event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if meeting.isInProgress {
            return "now · " + shorten(title, to: min(titleLimit, maximumLength - 6))
        }
        let suffix = " · " + countdown(meeting.secondsUntilStart(at: now))
        return shorten(title, to: min(titleLimit, maximumLength - suffix.count)) + suffix
    }

    public static func shorten(_ text: String, to limit: Int) -> String {
        let limit = max(1, limit)
        guard text.count > limit else { return text }
        return String(text.prefix(max(1, limit - 1))).trimmingCharacters(in: .whitespaces) + "…"
    }
}
