import Foundation

/// A recurring time rule in classic five-field cron form (minute, hour, day of month, month, day of week).
public struct Schedule: Sendable, Equatable {
    public private(set) var minutes: Set<Int>
    public private(set) var hours: Set<Int>
    public private(set) var daysOfMonth: Set<Int>
    public private(set) var months: Set<Int>
    /// 0 is Sunday.
    public private(set) var daysOfWeek: Set<Int>
    private let dayOfMonthRestricted: Bool
    private let dayOfWeekRestricted: Bool

    /// Parses a cron expression such as `0 8 * * 1-5`, `*/15 * * * *` or `30 9 1 jan,jul *`.
    public init?(cron: String) {
        let fields = cron.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5,
              let minutes = Self.parseField(fields[0], 0...59),
              let hours = Self.parseField(fields[1], 0...23),
              let days = Self.parseField(fields[2], 1...31),
              let months = Self.parseField(fields[3], 1...12, names: Self.monthNames),
              let weekdays = Self.parseField(fields[4], 0...7, names: Self.weekdayNames)
        else { return nil }
        self.minutes = minutes
        self.hours = hours
        daysOfMonth = days
        self.months = months
        // 7 is also Sunday.
        daysOfWeek = Set(weekdays.map { $0 % 7 })
        dayOfMonthRestricted = !fields[2].hasPrefix("*")
        dayOfWeekRestricted = !fields[4].hasPrefix("*")
    }

    /// Parses cron syntax or a plain-English phrase such as "every weekday at 8am".
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let schedule = Schedule(cron: trimmed) ?? Schedule(phrase: trimmed) {
            self = schedule
        } else {
            return nil
        }
    }

    // MARK: Next run

    /// The first matching minute strictly after `date`, or `nil` if none exists in the next few years.
    public func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        let cursor = Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60)
        let startOfFirstDay = calendar.startOfDay(for: cursor)
        let sortedHours = hours.sorted()
        let sortedMinutes = minutes.sorted()

        for dayOffset in 0..<(366 * 5) {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: startOfFirstDay),
                  matchesDay(day, calendar: calendar) else { continue }
            let floor = dayOffset == 0 ? cursor : day
            for hour in sortedHours {
                for minute in sortedMinutes {
                    guard let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                          candidate >= floor else { continue }
                    // A time inside a daylight-saving gap shifts; only accept exact matches.
                    let parts = calendar.dateComponents([.hour, .minute], from: candidate)
                    if parts.hour == hour && parts.minute == minute { return candidate }
                }
            }
        }
        return nil
    }

    private func matchesDay(_ day: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.month, .day, .weekday], from: day)
        guard let month = parts.month, let dom = parts.day, let weekday = parts.weekday,
              months.contains(month) else { return false }
        let dowMatch = daysOfWeek.contains(weekday - 1)
        let domMatch = daysOfMonth.contains(dom)
        // Cron semantics: when both are restricted, either one matching is enough.
        if dayOfMonthRestricted && dayOfWeekRestricted { return domMatch || dowMatch }
        if dayOfMonthRestricted { return domMatch }
        if dayOfWeekRestricted { return dowMatch }
        return true
    }

    // MARK: Cron fields

    private static let monthNames = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                                     "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
    private static let weekdayNames = ["sun": 0, "mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6]

    private static func parseField(_ field: String, _ range: ClosedRange<Int>, names: [String: Int] = [:]) -> Set<Int>? {
        var result = Set<Int>()
        for part in field.lowercased().split(separator: ",", omittingEmptySubsequences: false) {
            let stepSplit = part.split(separator: "/", omittingEmptySubsequences: false)
            guard stepSplit.count <= 2 else { return nil }
            var step = 1
            if stepSplit.count == 2 {
                guard let value = Int(stepSplit[1]), value > 0 else { return nil }
                step = value
            }
            let base = String(stepSplit[0])
            let low: Int
            var high: Int
            if base == "*" {
                (low, high) = (range.lowerBound, range.upperBound)
                // Day of week's 7 duplicates 0.
                if range.upperBound == 7 { high = 6 }
            } else if base.contains("-") {
                let ends = base.split(separator: "-", omittingEmptySubsequences: false)
                guard ends.count == 2, let a = value(String(ends[0]), names), let b = value(String(ends[1]), names), a <= b
                else { return nil }
                (low, high) = (a, b)
            } else {
                guard let single = value(base, names) else { return nil }
                low = single
                high = stepSplit.count == 2 ? range.upperBound : single
            }
            guard range.contains(low), range.contains(high) else { return nil }
            result.formUnion(stride(from: low, through: high, by: step))
        }
        return result.isEmpty ? nil : result
    }

    private static func value(_ text: String, _ names: [String: Int]) -> Int? {
        Int(text) ?? names[text]
    }
}

// MARK: - Plain English

extension Schedule {
    private static let weekdayWords: [(words: [String], day: Int)] = [
        (["sunday", "sundays", "sun"], 0), (["monday", "mondays", "mon"], 1), (["tuesday", "tuesdays", "tue", "tues"], 2),
        (["wednesday", "wednesdays", "wed"], 3), (["thursday", "thursdays", "thu", "thur", "thurs"], 4),
        (["friday", "fridays", "fri"], 5), (["saturday", "saturdays", "sat"], 6),
    ]

    /// Understands: "every minute", "every 15 minutes", "hourly", "every 2 hours", "daily at 9:30",
    /// "every day at 8am", "every weekday at 8am", "weekends at noon", "every monday and friday at 9am",
    /// "weekly on monday at 9", "monthly on the 1st at 9am", and a bare "at 6pm" (every day).
    init?(phrase: String) {
        var words = phrase.lowercased()
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        if words.first == "every" { words.removeFirst() }
        guard !words.isEmpty else { return nil }
        let text = words.joined(separator: " ")

        switch text {
        case "minute": self.init(cron: "* * * * *"); return
        case "hour", "hourly": self.init(cron: "0 * * * *"); return
        default: break
        }
        if let interval = Self.interval(words) { self.init(cron: interval); return }

        // Split "<days> at <time>".
        var time: (hour: Int, minute: Int)?
        var rest = words
        if let at = words.lastIndex(of: "at") {
            guard at + 1 < words.count, let parsed = Self.time(Array(words[(at + 1)...]).joined(separator: " ")) else { return nil }
            time = parsed
            rest = Array(words[..<at])
        } else if let last = words.last, let parsed = Self.time(last) {
            time = parsed
            rest.removeLast()
        }
        rest.removeAll { $0 == "on" || $0 == "the" || $0 == "and" }

        var dayOfMonth = "*"
        var weekdays: [Int] = []
        var matched = true
        switch rest.joined(separator: " ") {
        case "", "day", "daily": break
        case "weekday", "weekdays", "workday", "workdays", "weekly weekdays": weekdays = [1, 2, 3, 4, 5]
        case "weekend", "weekends": weekdays = [0, 6]
        case "week", "weekly": weekdays = [1]
        case "month", "monthly": dayOfMonth = "1"
        default: matched = false
        }
        if !matched {
            // Named days, ordinals ("1st", "15th"), or "weekly monday".
            matched = true
            var found: [Int] = []
            var ordinal: Int?
            for word in rest where word != "weekly" && word != "monthly" {
                if let day = Self.weekdayWords.first(where: { $0.words.contains(word) })?.day {
                    found.append(day)
                } else if let number = Self.ordinal(word) {
                    ordinal = number
                } else {
                    matched = false
                }
            }
            guard matched, ordinal != nil || !found.isEmpty else { return nil }
            weekdays = found
            if let ordinal { dayOfMonth = String(ordinal) }
        }
        guard let time else {
            // A day rule alone ("every weekday") needs a time of day.
            return nil
        }
        let dow = weekdays.isEmpty ? "*" : Set(weekdays).sorted().map(String.init).joined(separator: ",")
        self.init(cron: "\(time.minute) \(time.hour) \(dayOfMonth) * \(dow)")
    }

    private static func interval(_ words: [String]) -> String? {
        guard words.count == 2, let n = Int(words[0]), n > 0 else { return nil }
        switch words[1] {
        case "minute", "minutes", "min", "mins": return n < 60 ? "*/\(n) * * * *" : nil
        case "hour", "hours", "hr", "hrs": return n < 24 ? "0 */\(n) * * *" : nil
        default: return nil
        }
    }

    private static func ordinal(_ word: String) -> Int? {
        let digits = word.prefix { $0.isNumber }
        let suffix = word.dropFirst(digits.count)
        guard let value = Int(digits), (1...31).contains(value), ["", "st", "nd", "rd", "th"].contains(String(suffix)) else { return nil }
        return value
    }

    /// "8am", "8:30 pm", "08:30", "20:15", "noon", "midnight".
    private static func time(_ text: String) -> (hour: Int, minute: Int)? {
        var text = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: "")
        if text == "noon" { return (12, 0) }
        if text == "midnight" { return (0, 0) }
        var meridiem: String?
        if text.hasSuffix("am") || text.hasSuffix("pm") {
            meridiem = String(text.suffix(2))
            text.removeLast(2)
        }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let hour = Int(parts[0]) else { return nil }
        let minute = parts.count == 2 ? Int(parts[1]) : 0
        guard let minute, (0...59).contains(minute) else { return nil }
        switch meridiem {
        case "am": guard (1...12).contains(hour) else { return nil }; return (hour % 12, minute)
        case "pm": guard (1...12).contains(hour) else { return nil }; return (hour % 12 + 12, minute)
        default:
            // A bare number only counts as a time with a colon or in 24-hour range.
            guard (0...23).contains(hour) else { return nil }
            return (hour, minute)
        }
    }
}
