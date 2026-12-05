import Foundation
import NemoAI

/// Parses the dates models send as tool arguments: ISO 8601 with or without a time, offset or seconds.
public enum ToolDate {
    public struct Parsed: Sendable, Equatable {
        public var date: Date
        /// False for a bare day such as `2025-03-01`.
        public var hasTime: Bool
    }

    /// Times without an offset are read in `timeZone`.
    public static func parse(_ text: String, timeZone: TimeZone = .current) -> Parsed? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "T")
        guard !value.isEmpty else { return nil }

        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] {
            iso.formatOptions = options
            if let date = iso.date(from: value) { return Parsed(date: date, hasTime: true) }
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        for (format, hasTime) in [("yyyy-MM-dd'T'HH:mm:ss", true), ("yyyy-MM-dd'T'HH:mm", true), ("yyyy-MM-dd", false)] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return Parsed(date: date, hasTime: hasTime) }
        }
        return nil
    }

    /// A required date argument.
    public static func required(_ arguments: JSONValue, _ key: String, timeZone: TimeZone = .current) throws -> Parsed {
        let text = try arguments.requiredString(key)
        guard let parsed = parse(text, timeZone: timeZone) else {
            throw ToolError("“\(key)” must be an ISO 8601 date such as 2025-03-01 or 2025-03-01T14:30, got “\(text)”.")
        }
        return parsed
    }

    /// An optional date argument; present but unparseable values are an error.
    public static func optional(_ arguments: JSONValue, _ key: String, timeZone: TimeZone = .current) throws -> Parsed? {
        guard arguments.optionalString(key) != nil else { return nil }
        return try required(arguments, key, timeZone: timeZone)
    }

    /// Local wall-clock time with offset, the format tools report dates in.
    public static func format(_ date: Date, timeZone: TimeZone = .current, includeTime: Bool = true) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = includeTime ? "yyyy-MM-dd'T'HH:mmxxx (EEE)" : "yyyy-MM-dd (EEE)"
        return formatter.string(from: date)
    }
}
