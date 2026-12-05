import Foundation

/// Where a personal fact came from, in the order Settings › AI › Personalization shows them.
public enum PersonalSource: String, CaseIterable, Codable, Sendable, Identifiable {
    case account, contactCard, calendar, location, apps, developer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .account: "Account name"
        case .contactCard: "My Card in Contacts"
        case .calendar: "Calendar"
        case .location: "Location"
        case .apps: "Apps"
        case .developer: "Developer accounts"
        }
    }

    public var detail: String {
        switch self {
        case .account: "Your name from this Mac's user account."
        case .contactCard: "Name, job, family and (if you tick them) phone, email, address and birthday."
        case .calendar: "Your usual working hours and work domain, worked out from the last four weeks."
        case .location: "The city you're in, once. Nemo doesn't track your location."
        case .apps: "What you use this Mac for, from the apps you've installed, and your default browser and mail app."
        case .developer: "Your name and username from Git and the GitHub CLI."
        }
    }
}

/// Something Nemo could remember about the user, shown for review before it's saved.
public struct PersonalFact: Identifiable, Hashable, Sendable {
    /// Stable within one review, e.g. `contactCard.phone.0`.
    public var id: String
    public var source: PersonalSource
    /// The memory to save, in the user's own words.
    public var text: String
    /// Private details (phone, email, address, birthday) start unticked.
    public var isSensitive: Bool

    public init(id: String, source: PersonalSource, text: String, isSensitive: Bool = false) {
        self.id = id
        self.source = source
        self.text = text
        self.isSensitive = isSensitive
    }
}

/// The user's own card in Contacts, read on the Mac and turned into facts here.
public struct MeCard: Sendable, Equatable {
    public struct Labeled: Sendable, Equatable {
        public var label: String?
        public var value: String
        public init(label: String? = nil, value: String) {
            self.label = label
            self.value = value
        }
    }

    public var givenName = ""
    public var familyName = ""
    public var nickname = ""
    public var organization = ""
    public var jobTitle = ""
    public var phones: [Labeled] = []
    public var emails: [Labeled] = []
    /// One line each, e.g. "1 Infinite Loop, Cupertino, CA, United States".
    public var addresses: [Labeled] = []
    public var birthday: DateComponents?
    /// Related people; the label is the relation ("spouse", "mother").
    public var relations: [Labeled] = []
    /// Social profiles; the label is the service.
    public var socialProfiles: [Labeled] = []

    public init() {}
}

/// Builds facts from what the Mac knows. Pure, so the wording is tested.
public enum PersonalFacts {
    public static func account(fullName: String) -> [PersonalFact] {
        let name = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        return [PersonalFact(id: "account.name", source: .account, text: "My name is \(name)")]
    }

    public static func contactCard(_ card: MeCard, birthdayFormatter: (DateComponents) -> String? = Self.birthday) -> [PersonalFact] {
        var facts: [PersonalFact] = []
        func add(_ id: String, _ text: String, sensitive: Bool = false) {
            facts.append(PersonalFact(id: "contactCard.\(id)", source: .contactCard, text: text, isSensitive: sensitive))
        }
        let name = [card.givenName, card.familyName].map(trimmed).filter { !$0.isEmpty }.joined(separator: " ")
        if !name.isEmpty { add("name", "My name is \(name)") }
        let nickname = trimmed(card.nickname)
        if !nickname.isEmpty { add("nickname", "I go by \(nickname)") }
        let job = trimmed(card.jobTitle), organization = trimmed(card.organization)
        switch (job.isEmpty, organization.isEmpty) {
        case (false, false): add("job", "I work as \(article(job)) \(job) at \(organization)")
        case (false, true): add("job", "I work as \(article(job)) \(job)")
        case (true, false): add("job", "I work at \(organization)")
        case (true, true): break
        }
        for (index, relation) in card.relations.enumerated() {
            guard let label = relation.label.map(cleanLabel), !label.isEmpty, !trimmed(relation.value).isEmpty else { continue }
            add("relation.\(index)", "My \(label)'s name is \(trimmed(relation.value))")
        }
        for (index, phone) in card.phones.enumerated() where !trimmed(phone.value).isEmpty {
            add("phone.\(index)", "My \(labelPrefix(phone.label))phone number is \(trimmed(phone.value))", sensitive: true)
        }
        for (index, email) in card.emails.enumerated() where !trimmed(email.value).isEmpty {
            add("email.\(index)", "My \(labelPrefix(email.label))email address is \(trimmed(email.value))", sensitive: true)
        }
        for (index, address) in card.addresses.enumerated() where !trimmed(address.value).isEmpty {
            add("address.\(index)", "My \(labelPrefix(address.label))address is \(trimmed(address.value))", sensitive: true)
        }
        if let birthday = card.birthday, let text = birthdayFormatter(birthday) {
            add("birthday", "My birthday is \(text)", sensitive: true)
        }
        for (index, profile) in card.socialProfiles.enumerated() {
            guard let service = profile.label.map(trimmed), !service.isEmpty, !trimmed(profile.value).isEmpty else { continue }
            add("social.\(index)", "My \(service) username is \(trimmed(profile.value))")
        }
        return facts
    }

    /// "14 March" or "14 March 1990".
    public static func birthday(_ components: DateComponents) -> String? {
        guard let month = components.month, let day = components.day, (1...12).contains(month) else { return nil }
        let monthName = DateFormatter().monthSymbols?[month - 1] ?? "\(month)"
        if let year = components.year { return "\(day) \(monthName) \(year)" }
        return "\(day) \(monthName)"
    }

    /// A calendar event, reduced to what working hours need.
    public struct EventTime: Sendable {
        public var start: Date
        public var end: Date
        public init(start: Date, end: Date) {
            self.start = start
            self.end = end
        }
    }

    /// Typical working hours from weekday events (the median first start and last end over days that had
    /// events), and a work domain from the calendar accounts' email addresses.
    public static func calendar(events: [EventTime], accounts: [String], calendar: Calendar = .current) -> [PersonalFact] {
        var facts: [PersonalFact] = []
        var days: [Date: (first: Int, last: Int)] = [:]
        for event in events where !calendar.isDateInWeekend(event.start) && event.end > event.start {
            let day = calendar.startOfDay(for: event.start)
            let start = minutes(event.start, calendar), end = calendar.isDate(event.end, inSameDayAs: event.start)
                ? minutes(event.end, calendar) : 24 * 60
            let current = days[day] ?? (start, end)
            days[day] = (min(current.first, start), max(current.last, end))
        }
        if days.count >= 5 {
            let start = median(days.values.map(\.first)), end = median(days.values.map(\.last))
            if end - start >= 120 {
                facts.append(PersonalFact(id: "calendar.hours", source: .calendar,
                                          text: "My workday usually runs from \(clock(start)) to \(clock(end))"))
            }
        }
        if let domain = workDomain(accounts) {
            facts.append(PersonalFact(id: "calendar.domain", source: .calendar, text: "My work email domain is \(domain)"))
        }
        return facts
    }

    private static let personalDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com", "outlook.com", "hotmail.com", "live.com",
        "yahoo.com", "aol.com", "proton.me", "protonmail.com", "fastmail.com", "hey.com", "gmx.com", "zoho.com",
    ]

    /// The most common non-personal email domain among `accounts`.
    static func workDomain(_ accounts: [String]) -> String? {
        var counts: [String: Int] = [:]
        for account in accounts {
            guard let at = account.lastIndex(of: "@") else { continue }
            let domain = account[account.index(after: at)...].lowercased().trimmingCharacters(in: .whitespaces)
            guard domain.contains("."), !personalDomains.contains(domain) else { continue }
            counts[domain, default: 0] += 1
        }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
    }

    public static func location(city: String?, region: String?, country: String?) -> [PersonalFact] {
        let parts = [city, region, country].compactMap { $0.map(trimmed) }.filter { !$0.isEmpty }
        var unique: [String] = []
        for part in parts where !unique.contains(part) { unique.append(part) }
        guard !unique.isEmpty, city.map(trimmed)?.isEmpty == false else { return [] }
        return [PersonalFact(id: "location.city", source: .location, text: "I'm based in \(unique.joined(separator: ", "))")]
    }

    /// What some well-known apps say about how the user spends their time.
    static let appInterests: [(interest: String, apps: [String])] = [
        ("I develop software", ["Xcode", "Visual Studio Code", "Cursor", "IntelliJ IDEA", "PyCharm", "WebStorm",
                                "Android Studio", "Zed", "Nova", "Sublime Text", "iTerm", "Warp", "Ghostty", "Docker",
                                "GitHub Desktop", "Tower", "Fork"]),
        ("I do design work", ["Figma", "Sketch", "Affinity Designer", "Affinity Designer 2", "Adobe Illustrator",
                              "Adobe Photoshop", "Pixelmator Pro", "Framer"]),
        ("I edit video", ["Final Cut Pro", "DaVinci Resolve", "Adobe Premiere Pro", "iMovie"]),
        ("I make music", ["Logic Pro", "GarageBand", "Ableton Live", "MainStage"]),
        ("I edit photos", ["Lightroom", "Adobe Lightroom Classic", "Capture One", "Darkroom"]),
        ("I write a lot", ["Ulysses", "Scrivener", "iA Writer", "Bear"]),
        ("I take notes in Obsidian", ["Obsidian"]),
        ("I use Notion", ["Notion"]),
    ]

    /// Facts from installed app names (without ".app") and the default browser and mail app names.
    public static func apps(installed: [String], browser: String?, mail: String?) -> [PersonalFact] {
        let installed = Set(installed)
        var facts: [PersonalFact] = []
        for (index, entry) in appInterests.enumerated() {
            let found = entry.apps.filter(installed.contains)
            guard !found.isEmpty else { continue }
            let text = entry.apps.count == 1 ? entry.interest : "\(entry.interest) (I use \(list(Array(found.prefix(3)))))"
            facts.append(PersonalFact(id: "apps.\(index)", source: .apps, text: text))
        }
        if let browser = browser.map(trimmed), !browser.isEmpty {
            facts.append(PersonalFact(id: "apps.browser", source: .apps, text: "My web browser is \(browser)"))
        }
        if let mail = mail.map(trimmed), !mail.isEmpty {
            facts.append(PersonalFact(id: "apps.mail", source: .apps, text: "I use \(mail) for email"))
        }
        return facts
    }

    public static func developer(gitConfig: String?, ghHosts: String?) -> [PersonalFact] {
        var facts: [PersonalFact] = []
        let git: (name: String?, email: String?) = gitConfig.map(GitConfig.user) ?? (nil, nil)
        if let name = git.name {
            let email = git.email.map { " <\($0)>" } ?? ""
            facts.append(PersonalFact(id: "developer.git", source: .developer, text: "I commit to Git as \(name)\(email)",
                                      isSensitive: git.email != nil))
        }
        if let user = ghHosts.flatMap(GitHubHosts.user) {
            facts.append(PersonalFact(id: "developer.github", source: .developer, text: "My GitHub username is \(user)"))
        }
        return facts
    }

    // MARK: Helpers

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Contacts labels look like `_$!<Mobile>!$_`.
    static func cleanLabel(_ label: String) -> String {
        var label = label
        if label.hasPrefix("_$!<"), label.hasSuffix(">!$_") { label = String(label.dropFirst(4).dropLast(4)) }
        return trimmed(label).lowercased()
    }

    private static func labelPrefix(_ label: String?) -> String {
        guard let label = label.map(cleanLabel), !label.isEmpty, !["other", "main"].contains(label) else { return "" }
        if label == "iphone" { return "mobile " }
        return label + " "
    }

    private static func article(_ word: String) -> String {
        guard let first = word.lowercased().first else { return "a" }
        return "aeiou".contains(first) ? "an" : "a"
    }

    private static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }

    private static func minutes(_ date: Date, _ calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    private static func median(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// Rounded to the nearest quarter hour, in 24-hour form.
    static func clock(_ minutes: Int) -> String {
        let rounded = min((minutes + 7) / 15 * 15, 24 * 60 - 15)
        return String(format: "%02d:%02d", rounded / 60, rounded % 60)
    }
}

/// Reads `[user] name` and `email` from a Git config file.
enum GitConfig {
    static func user(_ text: String) -> (name: String?, email: String?) {
        var section = "", name: String?, email: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") {
                section = line.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()
                continue
            }
            guard section == "user", let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 { value = String(value.dropFirst().dropLast()) }
            guard !value.isEmpty else { continue }
            if key == "name" { name = value } else if key == "email" { email = value }
        }
        return (name, email)
    }
}

/// Reads the signed-in github.com user from the GitHub CLI's `hosts.yml`.
enum GitHubHosts {
    static func user(_ text: String) -> String? {
        var inGitHub = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if !line.hasPrefix(" "), !line.hasPrefix("\t") {
                inGitHub = line.trimmingCharacters(in: .whitespaces) == "github.com:"
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if inGitHub, trimmed.hasPrefix("user:") {
                let user = trimmed.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                return user.isEmpty ? nil : user
            }
        }
        return nil
    }
}

/// Settings and device details that change, sent fresh with each request instead of being remembered.
public struct PersonalContext: Sendable, Equatable {
    public var locale: Locale
    public var timeZone: TimeZone
    public var device: String?
    public var systemVersion: String?

    public init(locale: Locale = .current, timeZone: TimeZone = .current, device: String? = nil, systemVersion: String? = nil) {
        self.locale = locale
        self.timeZone = timeZone
        self.device = device
        self.systemVersion = systemVersion
    }

    /// A short section for the system prompt.
    public var promptSection: String {
        var lines = ["Region and language: \(locale.identifier)", "Time zone: \(timeZone.identifier)"]
        let metric = locale.measurementSystem != .us
        lines.append("Units: \(metric ? "metric" : "US customary"), temperatures in \(metric ? "°C" : "°F")")
        let twelveHour = locale.hourCycle == .zeroToEleven || locale.hourCycle == .oneToTwelve
        lines.append("Clock: \(twelveHour ? "12-hour" : "24-hour")")
        if let currency = locale.currency?.identifier { lines.append("Currency: \(currency)") }
        lines.append("Week starts on \(locale.firstDayOfWeek.rawValue.capitalized)")
        if let device { lines.append("Device: \(device)\(systemVersion.map { ", \($0)" } ?? "")") }
        return "About the user's Mac (use these conventions unless asked otherwise):\n"
            + lines.map { "- \($0)" }.joined(separator: "\n")
    }

    public static func adding(_ context: PersonalContext?, to system: String?) -> String? {
        guard let context else { return system }
        return [system, context.promptSection].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
