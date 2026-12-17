import Foundation

/// The kind of browser app that will open a routed link.
public enum LinkBrowserKind: Sendable, Equatable {
    /// Safari, which supports named profile windows.
    case safari
    /// Chromium-family browsers, which support profile directories.
    case chromium
    /// Any other app. Profiles do not apply, and Dia or Arc handle profiles internally.
    case other
}

/// Bundle identifiers Nemo knows about for link routing.
public enum LinkRoutingBrowsers {
    public static let safariBundleID = "com.apple.Safari"

    private static let chromiumBundleIDs: Set<String> = [
        "com.brave.browser",
        "net.imput.helium",
        "com.google.chrome",
        "com.microsoft.edgemac",
        "com.vivaldi.vivaldi",
        "org.chromium.chromium",
    ]

    public static func kind(forBundleID bundleID: String) -> LinkBrowserKind {
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == safariBundleID.lowercased() { return .safari }
        if chromiumBundleIDs.contains(normalized) { return .chromium }
        return .other
    }
}

/// The browser app and optional profile that opens a routed link.
public struct LinkRoutingTarget: Codable, Equatable, Sendable {
    public var browserBundleID: String
    /// Safari profile name or Chromium profile directory. Always `nil` for browsers without profiles,
    /// and `nil` means that browser's default profile.
    public var profile: String?

    public init(browserBundleID: String, profile: String? = nil) {
        let bundleID = browserBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProfile = profile?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.browserBundleID = bundleID
        self.profile = LinkRoutingBrowsers.kind(forBundleID: bundleID) == .other || trimmedProfile.isEmpty
            ? nil
            : trimmedProfile
    }

    public static func safari(profile: String? = nil) -> LinkRoutingTarget {
        LinkRoutingTarget(browserBundleID: LinkRoutingBrowsers.safariBundleID, profile: profile)
    }

    private enum CodingKeys: String, CodingKey {
        case browserBundleID, profile
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            browserBundleID: try container.decode(String.self, forKey: .browserBundleID),
            profile: try container.decodeIfPresent(String.self, forKey: .profile)
        )
    }
}

/// How Nemo opens a link once it knows the target browser's kind.
public enum LinkLaunchPlan: Equatable, Sendable {
    case safari(profile: String?)
    case chromium(bundleID: String, profileDirectory: String)
    case app(bundleID: String)

    /// `installedKind` is the kind of the app installed at `target.browserBundleID`.
    public init(target: LinkRoutingTarget, installedKind: LinkBrowserKind) {
        switch installedKind {
        case .safari:
            self = .safari(profile: target.profile)
        case .chromium:
            self = .chromium(bundleID: target.browserBundleID, profileDirectory: target.profile ?? "Default")
        case .other:
            self = .app(bundleID: target.browserBundleID)
        }
    }
}

/// One ordered website rule. Links for `website` open in `target`, optionally only when they come from one of `sourceAppBundleIDs`.
public struct LinkRoutingRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var website: String
    public var target: LinkRoutingTarget
    /// Apps that must have sent the link. Empty matches links from any app.
    public var sourceAppBundleIDs: [String]
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        website: String,
        target: LinkRoutingTarget,
        sourceAppBundleIDs: [String] = [],
        enabled: Bool = true
    ) {
        self.id = id
        self.website = website
        self.target = target
        self.sourceAppBundleIDs = Self.normalizedBundleIDs(sourceAppBundleIDs)
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, website, target, sourceAppBundleIDs, enabled
    }

    /// Rules saved before multi-browser routing stored a Safari profile name in `profile`.
    private enum LegacyCodingKeys: String, CodingKey {
        case profile
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let target: LinkRoutingTarget
        if let decoded = try container.decodeIfPresent(LinkRoutingTarget.self, forKey: .target) {
            target = decoded
        } else {
            target = .safari(profile: try legacy.decodeIfPresent(String.self, forKey: .profile))
        }
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            website: try container.decode(String.self, forKey: .website),
            target: target,
            sourceAppBundleIDs: try container.decodeIfPresent([String].self, forKey: .sourceAppBundleIDs) ?? [],
            enabled: try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        )
    }

    public func matches(_ url: URL, sourceAppBundleID: String? = nil) -> Bool {
        guard enabled, matchesWebsite(url) else { return false }
        guard !sourceAppBundleIDs.isEmpty else { return true }
        guard let source = sourceAppBundleID.map(Self.normalizedBundleID) else { return false }
        return sourceAppBundleIDs.contains { Self.normalizedBundleID($0) == source }
    }

    private func matchesWebsite(_ url: URL) -> Bool {
        guard let ruleHost = Self.normalizedHost(from: website),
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

    private static func normalizedBundleID(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedBundleIDs(_ values: [String]) -> [String] {
        values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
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

/// Persistable link-routing settings. Older saves contain only a Safari profile name, which decodes as a Safari target.
public struct LinkRoutingConfiguration: Codable, Equatable, Sendable {
    public static let defaultProfile = "Personal"

    public var enabled: Bool
    public var defaultTarget: LinkRoutingTarget
    public var rules: [LinkRoutingRule]

    public init(
        enabled: Bool = false,
        defaultTarget: LinkRoutingTarget = .safari(profile: Self.defaultProfile),
        rules: [LinkRoutingRule] = []
    ) {
        self.enabled = enabled
        self.defaultTarget = defaultTarget
        self.rules = rules
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, defaultTarget, rules
    }

    /// Older saves stored the default as a Safari profile name in `defaultProfile`.
    private enum LegacyCodingKeys: String, CodingKey {
        case defaultProfile
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let defaultTarget: LinkRoutingTarget
        if let decoded = try container.decodeIfPresent(LinkRoutingTarget.self, forKey: .defaultTarget) {
            defaultTarget = decoded
        } else {
            let profile = try legacy.decodeIfPresent(String.self, forKey: .defaultProfile)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            defaultTarget = .safari(profile: profile.isEmpty ? Self.defaultProfile : profile)
        }
        self.init(
            enabled: try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            defaultTarget: defaultTarget,
            rules: try container.decodeIfPresent([LinkRoutingRule].self, forKey: .rules) ?? []
        )
    }

    /// The first enabled matching rule wins. A rule without a profile uses the default target's profile
    /// when both use the same browser.
    public func target(for url: URL, sourceAppBundleID: String? = nil) -> LinkRoutingTarget {
        guard let rule = rules.first(where: { $0.matches(url, sourceAppBundleID: sourceAppBundleID) }) else {
            return defaultTarget
        }
        if rule.target.profile == nil, rule.target.browserBundleID == defaultTarget.browserBundleID {
            return defaultTarget
        }
        return rule.target
    }
}
