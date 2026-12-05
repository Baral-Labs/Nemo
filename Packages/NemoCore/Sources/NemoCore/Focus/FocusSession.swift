import Foundation

public struct FocusSession: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var startedAt: Date
    /// Absolute end, so the session survives sleep and relaunch.
    public var endsAt: Date

    public var plannedDuration: TimeInterval { endsAt.timeIntervalSince(startedAt) }
    public func remaining(at now: Date) -> TimeInterval { max(0, endsAt.timeIntervalSince(now)) }
    public func isExpired(at now: Date) -> Bool { now >= endsAt }
}

/// What a query in the Focus scope means.
public enum FocusCommand: Sendable, Equatable {
    case start(seconds: TimeInterval)
    case end
    /// A bare `focus`: start with the default duration.
    case startDefault
}

public enum FocusCommandParser {
    public static func parse(_ text: String, now: Date = .now, calendar: Calendar = .current) -> FocusCommand? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return .startDefault }
        if ["end", "stop", "off", "cancel", "done", "quit"].contains(trimmed) { return .end }
        guard let parsed = DurationParser.parse(trimmed, now: now, calendar: calendar) else { return nil }
        return .start(seconds: parsed.seconds)
    }
}

/// The Focus session state machine: idle or active, ended by the user or by running out.
public struct FocusTracker: Sendable, Codable, Equatable {
    public enum EndReason: String, Sendable, Codable { case manual, expired }

    public private(set) var session: FocusSession?

    public init(session: FocusSession? = nil) {
        self.session = session
    }

    public static let maximumDuration: TimeInterval = 12 * 3600

    public var isActive: Bool { session != nil }

    /// Active, and not yet past its end.
    public func isActive(at now: Date) -> Bool { session.map { !$0.isExpired(at: now) } ?? false }

    /// Starts a session, replacing any current one. Returns nil for a duration outside 1 s…12 h.
    @discardableResult
    public mutating func start(seconds: TimeInterval, now: Date, id: UUID = UUID()) -> FocusSession? {
        guard seconds >= 1, seconds <= Self.maximumDuration else { return nil }
        let session = FocusSession(id: id, startedAt: now, endsAt: now.addingTimeInterval(seconds))
        self.session = session
        return session
    }

    /// Ends the session, returning it (nil when idle).
    @discardableResult
    public mutating func end() -> FocusSession? {
        defer { session = nil }
        return session
    }

    /// Ends the session if it has run out; call on every tick and on launch/wake.
    @discardableResult
    public mutating func expire(at now: Date) -> FocusSession? {
        guard let session, session.isExpired(at: now) else { return nil }
        return end()
    }
}

/// Normalises and matches blocked domains.
public enum DomainMatcher {
    /// `https://www.Facebook.com/x` → `facebook.com`. Nil when `input` doesn't look like a domain.
    public static func normalize(_ input: String) -> String? {
        guard let host = host(of: input) else { return nil }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard bare.contains("."), bare.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty }) else { return nil }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-.")
        guard bare.allSatisfy({ allowed.contains($0) || !$0.isASCII }) else { return nil }
        return bare
    }

    /// The lowercased host of a URL or bare domain, without port, credentials or trailing dot.
    public static func host(of input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var host = URLComponents(string: text)?.host?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    /// The blocked domain that `urlOrHost` falls under: equal to it or a subdomain of it, never a lookalike
    /// (`notfacebook.com`, `facebook.com.evil.com`).
    public static func blockedDomain(for urlOrHost: String, in blocked: [String]) -> String? {
        guard let host = host(of: urlOrHost) else { return nil }
        for entry in blocked {
            guard let domain = normalize(entry) else { continue }
            if host == domain || host.hasSuffix("." + domain) { return domain }
        }
        return nil
    }
}

/// Which apps Focus may block.
public enum BlockedAppPolicy {
    /// Never blocked, whatever the user configures.
    private static let protectedIdentifiers: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.systemuiserver", "com.apple.loginwindow",
        "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.windowserver",
        "com.apple.systempreferences", "com.apple.Spotlight", "com.apple.coreservices.uiagent",
        "com.apple.SecurityAgent", "com.apple.ScreenSaver.Engine", "com.apple.UserNotificationCenter",
    ]

    public static func canBlock(_ bundleIdentifier: String, ownBundleIdentifier: String?) -> Bool {
        let id = bundleIdentifier.lowercased()
        if id == ownBundleIdentifier?.lowercased() { return false }
        return !protectedIdentifiers.contains { $0.lowercased() == id }
    }

    /// The blocked identifiers that may actually be enforced.
    public static func enforceable(_ blocked: [String], ownBundleIdentifier: String?) -> [String] {
        blocked.filter { canBlock($0, ownBundleIdentifier: ownBundleIdentifier) }
    }
}

public enum FocusPresets {
    public struct Preset: Sendable, Identifiable, Hashable {
        public let name: String
        public let domains: [String]
        public var id: String { name }
    }

    public static let websites: [Preset] = [
        Preset(name: "Social media", domains: ["facebook.com", "instagram.com", "x.com", "twitter.com", "tiktok.com", "snapchat.com", "linkedin.com", "threads.net"]),
        Preset(name: "News", domains: ["news.ycombinator.com", "cnn.com", "bbc.com", "nytimes.com", "theguardian.com", "foxnews.com", "washingtonpost.com", "reuters.com"]),
        Preset(name: "Video & streaming", domains: ["youtube.com", "netflix.com", "twitch.tv", "primevideo.com", "disneyplus.com"]),
        Preset(name: "Forums", domains: ["reddit.com", "quora.com", "9gag.com"]),
    ]
}
