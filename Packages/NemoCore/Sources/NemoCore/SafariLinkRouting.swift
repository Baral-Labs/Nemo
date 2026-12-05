import Foundation

/// One ordered website-to-Safari-profile rule.
public struct SafariLinkRoutingRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var website: String
    public var profile: String
    public var enabled: Bool

    public init(id: UUID = UUID(), website: String, profile: String, enabled: Bool = true) {
        self.id = id
        self.website = website
        self.profile = profile
        self.enabled = enabled
    }

    public func matches(_ url: URL) -> Bool {
        guard enabled,
              let ruleHost = Self.normalizedHost(from: website),
              let urlHost = url.host(percentEncoded: false)?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              ["http", "https"].contains(url.scheme?.lowercased()) else {
            return false
        }

        if ruleHost.hasPrefix("*.") {
            let suffix = String(ruleHost.dropFirst(2))
            return urlHost.hasSuffix("." + suffix)
        }
        return urlHost == ruleHost || urlHost.hasSuffix("." + ruleHost)
    }

    private static func normalizedHost(from value: String) -> String? {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }

        if !text.contains("://") {
            text = "https://" + text
        }
        guard let host = URLComponents(string: text)?.host?
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              !host.isEmpty else {
            return nil
        }
        return host
    }
}

/// Pure matching helpers for Safari profile windows and File menu items.
public enum SafariProfileMatcher {
    /// One candidate menu item inspected from Safari's File menu or its "New Window" submenu.
    public struct MenuCandidate: Equatable, Sendable {
        public let title: String
        public let isInNewWindowSubmenu: Bool

        public init(title: String, isInNewWindowSubmenu: Bool) {
            self.title = title
            self.isInNewWindowSubmenu = isInNewWindowSubmenu
        }
    }

    public enum MenuMatch: Equatable, Sendable {
        case matched(index: Int)
        case notFound(availableProfiles: [String])
    }

    /// Returns whether a Safari window title explicitly identifies `profile`.
    public static func windowMatches(title: String, profile: String) -> Bool {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedProfile = profile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTitle.isEmpty, !normalizedProfile.isEmpty else { return false }

        if normalizedTitle.compare(normalizedProfile, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return true
        }
        // Safari prefixes named profile windows with em-dash / en-dash (not ASCII hyphen,
        // which web page titles routinely use, e.g. "Work - Dashboard").
        for separator in [" — ", " – "] {
            let prefix = normalizedProfile + separator
            if normalizedTitle.count >= prefix.count {
                let start = normalizedTitle.prefix(prefix.count)
                if start.compare(prefix, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
                    return true
                }
            }
        }
        return false
    }

    /// Picks the best open Safari window index for `profile`.
    /// Prefers an explicit `<Profile> — …` window; when targeting the default profile and
    /// `knownProfiles` is available, also matches an unprefixed window that does not belong to
    /// any other known profile (Safari often omits the prefix on default/Personal windows).
    public static func bestMatchingWindowIndex(
        titles: [String],
        profile: String,
        defaultProfile: String = SafariLinkRoutingConfiguration.defaultProfile,
        knownProfiles: [String] = []
    ) -> Int? {
        if let explicit = titles.firstIndex(where: { windowMatches(title: $0, profile: profile) }) {
            return explicit
        }

        let target = profile.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDefault = defaultProfile.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDefaultTarget =
            target.compare(trimmedDefault, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            || target.compare(SafariLinkRoutingConfiguration.defaultProfile, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        guard isDefaultTarget, !knownProfiles.isEmpty else { return nil }

        let otherProfiles = knownProfiles.filter {
            $0.compare(target, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
        }
        return titles.firstIndex { title in
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            return !otherProfiles.contains { windowMatches(title: trimmed, profile: $0) }
        }
    }

    /// Extracts the Safari profile name from a menu item title when it represents a named profile window.
    /// Returns `nil` for generic items like "New Window" and "New Private Window".
    public static func profileName(from candidate: MenuCandidate) -> String? {
        let trimmed = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.caseInsensitiveCompare("New Window") == .orderedSame ||
           trimmed.caseInsensitiveCompare("New Private Window") == .orderedSame {
            return nil
        }
        if let extracted = stripNewWindowWrapper(trimmed) {
            if extracted.caseInsensitiveCompare("Private") == .orderedSame { return nil }
            return extracted
        }
        if candidate.isInNewWindowSubmenu {
            if trimmed.caseInsensitiveCompare("Private") == .orderedSame ||
               trimmed.caseInsensitiveCompare("Private Window") == .orderedSame {
                return nil
            }
            return trimmed
        }
        return nil
    }

    /// Picks the best matching menu item index for `profile` from Safari's File menu candidates.
    public static func matchMenuItem(
        in candidates: [MenuCandidate],
        profile: String,
        defaultProfile: String = SafariLinkRoutingConfiguration.defaultProfile
    ) -> MenuMatch {
        let target = profile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return .notFound(availableProfiles: availableProfiles(in: candidates)) }

        let expectedDirect = "New \(target) Window"

        // 1. Exact "New <Profile> Window" match (direct File menu item or inside "New Window" submenu).
        if let idx = candidates.firstIndex(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .compare(expectedDirect, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            return .matched(index: idx)
        }

        // 2. Exact "<Profile>" match inside the "New Window" submenu.
        if let idx = candidates.firstIndex(where: {
            $0.isInNewWindowSubmenu &&
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .compare(target, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            return .matched(index: idx)
        }

        // 3. Extracted profile name match (handles extra whitespace or diacritics).
        if let idx = candidates.firstIndex(where: { candidate in
            guard let name = profileName(from: candidate) else { return false }
            return name.compare(target, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            return .matched(index: idx)
        }

        let available = availableProfiles(in: candidates)

        // 4. Single-profile Safari fallback: when Safari exposes no named profiles at all and the
        // requested profile is the default profile, open a regular "New Window".
        if available.isEmpty {
            let trimmedDefault = defaultProfile.trimmingCharacters(in: .whitespacesAndNewlines)
            let isDefaultRequest =
                target.compare(trimmedDefault, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame ||
                target.compare(SafariLinkRoutingConfiguration.defaultProfile, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            if isDefaultRequest,
               let idx = candidates.firstIndex(where: {
                   !$0.isInNewWindowSubmenu &&
                   $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                       .caseInsensitiveCompare("New Window") == .orderedSame
               }) {
                return .matched(index: idx)
            }
        }

        return .notFound(availableProfiles: available)
    }

    public static func availableProfiles(in candidates: [MenuCandidate]) -> [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for candidate in candidates {
            guard let name = profileName(from: candidate) else { continue }
            let key = name.lowercased()
            if seen.insert(key).inserted {
                names.append(name)
            }
        }
        return names
    }

    private static func stripNewWindowWrapper(_ title: String) -> String? {
        let lower = title.lowercased()
        guard lower.hasPrefix("new "), lower.hasSuffix(" window") else { return nil }
        let start = title.index(title.startIndex, offsetBy: 4)
        let end = title.index(title.endIndex, offsetBy: -7)
        guard start < end else { return nil }
        let middle = title[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        return middle.isEmpty ? nil : middle
    }
}

/// Persistable settings for routing web links to named Safari profiles.
public struct SafariLinkRoutingConfiguration: Codable, Equatable, Sendable {
    public static let defaultProfile = "Personal"

    public var enabled: Bool
    public var defaultProfile: String
    public var rules: [SafariLinkRoutingRule]

    public init(
        enabled: Bool = false,
        defaultProfile: String = Self.defaultProfile,
        rules: [SafariLinkRoutingRule] = []
    ) {
        self.enabled = enabled
        self.defaultProfile = defaultProfile
        self.rules = rules
    }

    public func profile(for url: URL) -> String {
        if let selected = rules.first(where: { $0.matches(url) })?
            .profile.trimmingCharacters(in: .whitespacesAndNewlines),
           !selected.isEmpty {
            return selected
        }
        let fallback = defaultProfile.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? Self.defaultProfile : fallback
    }
}
