import Foundation

/// Handles "time in tokyo", "now in london" and "3pm london in new york".
enum TimeZoneCalculator {
    static func evaluate(_ query: String, context: CalculatorContext) -> CalculatorResult? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespaces)

        if let match = lower.wholeMatch(of: /(?:time|now|current time|what time is it)\s+(?:in|at)\s+(.+)/),
           let zone = zone(named: String(match.1), context: context) {
            return result(input: query, date: context.now, zone: zone, context: context)
        }

        let pattern = /(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\s+(?:(.+?)\s+)?(?:to|in)\s+(.+)/
        if let match = lower.wholeMatch(of: pattern), match.2 != nil || match.3 != nil,
           let target = zone(named: String(match.5), context: context) {
            let source = match.4.map { zone(named: String($0), context: context) } ?? context.timeZone
            guard let source, var hour = Int(match.1), hour <= 23 else { return nil }
            let minute = match.2.flatMap { Int($0) } ?? 0
            guard minute < 60 else { return nil }
            if let meridiem = match.3 {
                guard (1...12).contains(hour) else { return nil }
                if meridiem == "pm", hour != 12 { hour += 12 }
                if meridiem == "am", hour == 12 { hour = 0 }
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = source
            guard let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: context.now) else { return nil }
            return result(input: query, date: date, zone: target, context: context)
        }
        return nil
    }

    static func zone(named rawName: String, context: CalculatorContext) -> TimeZone? {
        let name = rawName.trimmingCharacters(in: .whitespaces).lowercased()
        guard !name.isEmpty else { return nil }
        if name == "here" || name == "local" { return context.timeZone }
        if let id = aliases[name] { return TimeZone(identifier: id) }
        if let id = cities[name] { return TimeZone(identifier: id) }
        if name.count <= 5, name.allSatisfy(\.isLetter), let tz = TimeZone(abbreviation: name.uppercased()) { return tz }
        if name.contains("/"), let tz = TimeZone(identifier: rawName.trimmingCharacters(in: .whitespaces)) { return tz }
        return nil
    }

    private static func result(input: String, date: Date, zone: TimeZone, context: CalculatorContext) -> CalculatorResult {
        let formatter = DateFormatter()
        formatter.locale = context.locale
        formatter.timeZone = zone
        formatter.setLocalizedDateFormatFromTemplate("EEE d MMM jmm")
        let output = formatter.string(from: date)
        return CalculatorResult(
            kind: .time,
            input: input,
            inputLabel: "Time",
            output: output,
            outputLabel: displayName(zone),
            copyValue: output
        )
    }

    private static func displayName(_ zone: TimeZone) -> String {
        let city = zone.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") }
        return city ?? zone.identifier
    }

    private static let cities: [String: String] = {
        var map: [String: String] = [:]
        for id in TimeZone.knownTimeZoneIdentifiers {
            guard let last = id.split(separator: "/").last else { continue }
            map[last.replacingOccurrences(of: "_", with: " ").lowercased()] = id
        }
        return map
    }()

    private static let aliases: [String: String] = [
        "utc": "UTC", "gmt": "GMT", "zulu": "UTC",
        "sf": "America/Los_Angeles", "san francisco": "America/Los_Angeles", "seattle": "America/Los_Angeles",
        "la": "America/Los_Angeles", "silicon valley": "America/Los_Angeles", "pacific": "America/Los_Angeles",
        "nyc": "America/New_York", "boston": "America/New_York", "washington": "America/New_York", "dc": "America/New_York",
        "miami": "America/New_York", "atlanta": "America/New_York", "eastern": "America/New_York",
        "austin": "America/Chicago", "dallas": "America/Chicago", "houston": "America/Chicago", "central": "America/Chicago",
        "mountain": "America/Denver", "salt lake city": "America/Denver",
        "india": "Asia/Kolkata", "delhi": "Asia/Kolkata", "new delhi": "Asia/Kolkata", "mumbai": "Asia/Kolkata",
        "bangalore": "Asia/Kolkata", "bengaluru": "Asia/Kolkata", "hyderabad": "Asia/Kolkata", "chennai": "Asia/Kolkata",
        "pune": "Asia/Kolkata", "ist": "Asia/Kolkata",
        "china": "Asia/Shanghai", "beijing": "Asia/Shanghai", "shenzhen": "Asia/Shanghai",
        "japan": "Asia/Tokyo", "korea": "Asia/Seoul", "uk": "Europe/London", "england": "Europe/London",
        "france": "Europe/Paris", "germany": "Europe/Berlin", "munich": "Europe/Berlin", "spain": "Europe/Madrid",
        "italy": "Europe/Rome", "netherlands": "Europe/Amsterdam", "switzerland": "Europe/Zurich",
        "sydney": "Australia/Sydney", "australia": "Australia/Sydney", "uae": "Asia/Dubai", "singapore": "Asia/Singapore",
        "hong kong": "Asia/Hong_Kong", "brazil": "America/Sao_Paulo", "toronto": "America/Toronto",
        "vancouver": "America/Vancouver", "canada": "America/Toronto", "mexico": "America/Mexico_City",
        "pst": "America/Los_Angeles", "pdt": "America/Los_Angeles", "pt": "America/Los_Angeles",
        "est": "America/New_York", "edt": "America/New_York", "et": "America/New_York",
        "cst": "America/Chicago", "cdt": "America/Chicago", "mst": "America/Denver", "mdt": "America/Denver",
        "cet": "Europe/Paris", "cest": "Europe/Paris", "bst": "Europe/London", "jst": "Asia/Tokyo",
        "aest": "Australia/Sydney", "sgt": "Asia/Singapore",
    ]
}
