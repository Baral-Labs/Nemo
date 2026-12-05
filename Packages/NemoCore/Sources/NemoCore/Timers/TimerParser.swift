import Foundation

/// A duration (and optional label) typed in natural language: "25m tea", "1h30m", "1:30", "at 15:30".
public struct ParsedDuration: Sendable, Equatable {
    public var seconds: TimeInterval
    public var label: String

    public init(seconds: TimeInterval, label: String = "") {
        self.seconds = seconds
        self.label = label
    }
}

public enum DurationParser {
    /// Longest accepted duration.
    public static let maximum: TimeInterval = 100 * 3600

    private static let unit = #"(?:hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)(?![a-z])"#
    private static let compound = #"(?:\d+(?:[.,]\d+)?\s*"# + unit + #"\s*)+"#
    private static let clock = #"\d{1,3}:\d{2}(?::\d{2})?"#

    /// Parses `text` into a duration and a label. A leading or trailing duration is accepted
    /// (`25m tea`, `tea 25m`), as are `in 10 minutes`, `1:30` (1 min 30 s), a bare number of minutes, and `at 15:30`/`at 3pm`
    /// (the next time the clock reads that, resolved against `now`).
    public static func parse(_ text: String, now: Date = .now, calendar: Calendar = .current) -> ParsedDuration? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = parseAbsolute(trimmed, now: now, calendar: calendar) { return absolute }
        if match(#"^at\s+\d"#, in: trimmed) != nil { return nil }

        let prefix = #"^(?:in\s+)?(?:(\#(compound))|(\#(clock))|(\d+))(?:\s+(.*))?$"#
        if let groups = match(prefix, in: trimmed) {
            let seconds: TimeInterval?
            if let value = groups[1] { seconds = compoundSeconds(value) }
            else if let value = groups[2] { seconds = clockSeconds(value) }
            else if let value = groups[3] { seconds = Double(value).map { $0 * 60 } }
            else { seconds = nil }
            return result(seconds, label: groups[4])
        }
        let suffix = #"^(.+?)\s+(?:in\s+)?(?:(\#(compound))|(\#(clock)))$"#
        if let groups = match(suffix, in: trimmed) {
            let seconds = groups[2].flatMap { compoundSeconds($0) } ?? groups[3].flatMap { clockSeconds($0) }
            return result(seconds, label: groups[1])
        }
        return nil
    }

    private static func result(_ seconds: TimeInterval?, label: String?) -> ParsedDuration? {
        guard let seconds, seconds > 0, seconds <= maximum else { return nil }
        return ParsedDuration(seconds: seconds, label: (label ?? "").trimmingCharacters(in: .whitespaces))
    }

    private static func parseAbsolute(_ text: String, now: Date, calendar: Calendar) -> ParsedDuration? {
        let pattern = #"^at\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?(?:\s+(.*))?$"#
        guard let groups = match(pattern, in: text), let rawHour = groups[1].flatMap(Int.init) else { return nil }
        let meridiem = groups[3]?.lowercased()
        guard groups[2] != nil || meridiem != nil else { return nil }
        let minute = groups[2].flatMap(Int.init) ?? 0
        var hour = rawHour
        if let meridiem {
            guard (1...12).contains(rawHour) else { return nil }
            hour = rawHour % 12 + (meridiem == "pm" ? 12 : 0)
        }
        guard hour < 24, minute < 60 else { return nil }
        let components = DateComponents(hour: hour, minute: minute, second: 0)
        guard let date = calendar.nextDate(after: now, matching: components, matchingPolicy: .nextTime) else { return nil }
        return result(date.timeIntervalSince(now), label: groups[4])
    }

    static func compoundSeconds(_ text: String) -> TimeInterval? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:[.,]\d+)?)\s*([a-z]+)"#, options: .caseInsensitive) else { return nil }
        var total: TimeInterval = 0
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let number = Range(match.range(at: 1), in: text), let unit = Range(match.range(at: 2), in: text),
                  let value = Double(text[number].replacingOccurrences(of: ",", with: ".")) else { return nil }
            switch text[unit].lowercased().first {
            case "h": total += value * 3600
            case "m": total += value * 60
            case "s": total += value
            default: return nil
            }
        }
        return total
    }

    static func clockSeconds(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 2: return parts[0] * 60 + parts[1]
        case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default: return nil
        }
    }

    /// Capture groups (index 0 is the whole match); absent groups are `nil`.
    private static func match(_ pattern: String, in text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}

/// What a query in the Timers scope means.
public enum TimerIntent: Sendable, Equatable {
    case timer(seconds: TimeInterval, label: String)
    case stopwatch
}

public enum TimerParser {
    public static func parse(_ text: String, now: Date = .now, calendar: Calendar = .current) -> TimerIntent? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "stopwatch" || trimmed == "sw" { return .stopwatch }
        guard let parsed = DurationParser.parse(text, now: now, calendar: calendar) else { return nil }
        return .timer(seconds: parsed.seconds, label: parsed.label)
    }
}

/// Compact time text for countdowns.
public enum DurationFormatter {
    /// "4:32" or "1:02:03", rounding up so a countdown reads 0:01 until it is really done.
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Stopwatch reading with tenths: "0:12.3", "1:02:03.4".
    public static func stopwatch(_ seconds: TimeInterval) -> String {
        let tenths = max(0, Int((seconds * 10).rounded(.down)))
        let total = tenths / 10
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        let base = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        return "\(base).\(tenths % 10)"
    }

    /// "1h 30m", "25m", "45s": for describing a duration rather than counting down.
    public static func spoken(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = total % 3600 / 60, s = total % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h)h") }
        if m > 0 { parts.append("\(m)m") }
        if s > 0 && h == 0 { parts.append("\(s)s") }
        return parts.isEmpty ? "0s" : parts.joined(separator: " ")
    }
}
