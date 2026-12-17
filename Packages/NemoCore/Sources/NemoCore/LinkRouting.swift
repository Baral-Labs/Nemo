import Foundation

/// A browser offered as a link target.
public struct LinkRoutingBrowser: Sendable {
    public enum Kind: Sendable { case safari, chromium, other }

    public let bundleID: String
    public let name: String
    public let kind: Kind
    let dataPath: String?

    public static let safariBundleID = "com.apple.Safari"

    /// Menu order is independent of history support. Arc manages its own profiles despite using Chromium storage.
    public static let supported: [Self] = [
        "safari", "chrome", "brave", "helium", "edge", "vivaldi", "chromium", "arc",
    ].compactMap { id in
        guard let browser = BrowserDefinition.all.first(where: { $0.id == id }) else { return nil }
        let kind: Kind = switch id {
        case "safari": .safari
        case "arc": .other
        default: .chromium
        }
        return Self(bundleID: browser.bundleIdentifier, name: browser.name, kind: kind,
                    dataPath: kind == .chromium ? browser.dataPath : nil)
    } + [
        Self(bundleID: "company.thebrowser.dia", name: "Dia", kind: .other, dataPath: nil),
    ]

    private static let byID = Dictionary(uniqueKeysWithValues: supported.map { ($0.bundleID.lowercased(), $0) })

    public static func lookup(_ bundleID: String) -> Self? {
        byID[bundleID.lowercased()]
    }
}

/// The browser app and optional profile that opens a routed link.
public struct LinkRoutingTarget: Codable, Equatable, Sendable {
    public let browserBundleID: String
    /// Safari profile name or Chromium profile directory. Always `nil` for browsers without profiles,
    /// and `nil` means that browser's default profile.
    public let profile: String?

    public var browser: LinkRoutingBrowser? { LinkRoutingBrowser.lookup(browserBundleID) }
    public var kind: LinkRoutingBrowser.Kind { browser?.kind ?? .other }
    public var launchProfile: String? { profile ?? (kind == .chromium ? "Default" : nil) }

    public init(browserBundleID: String, profile: String? = nil) {
        let bundleID = browserBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProfile = profile?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.browserBundleID = bundleID
        switch LinkRoutingBrowser.lookup(bundleID)?.kind {
        case .safari, .chromium: self.profile = trimmedProfile.isEmpty ? nil : trimmedProfile
        case .other, nil: self.profile = nil
        }
    }

    public static func safari(profile: String? = nil) -> LinkRoutingTarget {
        LinkRoutingTarget(browserBundleID: LinkRoutingBrowser.safariBundleID, profile: profile)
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

/// One ordered website rule. Links for `website` open in `target`, optionally only when they come from one of `sourceAppBundleIDs`.
public struct LinkRoutingRule: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var website: String {
        didSet { host = Self.normalizedHost(from: website) }
    }
    private var host: String?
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
        self.host = Self.normalizedHost(from: website)
        self.target = target
        self.sourceAppBundleIDs = sourceAppBundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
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
        let target = try container.decodeIfPresent(LinkRoutingTarget.self, forKey: .target)
            ?? .safari(profile: decoder.container(keyedBy: LegacyCodingKeys.self).decodeIfPresent(String.self, forKey: .profile))
        self.init(
            id: try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            website: try container.decode(String.self, forKey: .website),
            target: target,
            sourceAppBundleIDs: try container.decodeIfPresent([String].self, forKey: .sourceAppBundleIDs) ?? [],
            enabled: try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        )
    }

    fileprivate func matches(host urlHost: String, source: String?) -> Bool {
        guard enabled, let host else { return false }
        if host.hasPrefix("*.") {
            guard urlHost.hasSuffix(host.dropFirst()) else { return false }
        } else {
            guard urlHost == host || urlHost.hasSuffix("." + host) else { return false }
        }
        guard !sourceAppBundleIDs.isEmpty else { return true }
        guard let source else { return false }
        return sourceAppBundleIDs.contains { $0.caseInsensitiveCompare(source) == .orderedSame }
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
        let defaultTarget: LinkRoutingTarget
        if let decoded = try container.decodeIfPresent(LinkRoutingTarget.self, forKey: .defaultTarget) {
            defaultTarget = decoded
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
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
        guard !rules.isEmpty, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false)?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) else {
            return defaultTarget
        }
        let source = sourceAppBundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rule = rules.first(where: { $0.matches(host: host, source: source) }) else { return defaultTarget }
        if rule.target.profile == nil,
           rule.target.browserBundleID.caseInsensitiveCompare(defaultTarget.browserBundleID) == .orderedSame {
            return defaultTarget
        }
        return rule.target
    }
}

/// Keep the original defaults key and migrate only on an explicit edit. A failed decode is
/// distinct from a fresh install: an empty settings form must never replace unreadable rules.
@MainActor
public final class LinkRoutingStore {
    private let defaults: UserDefaults
    private let key = "safariLinkRouting"
    private var cached: (data: Data, configuration: LinkRoutingConfiguration?)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var configuration: LinkRoutingConfiguration? {
        guard let value = defaults.object(forKey: key) else {
            cached = nil
            return LinkRoutingConfiguration()
        }
        guard let data = value as? Data else { return nil }
        if let cached, cached.data == data { return cached.configuration }
        let decoded = try? JSONDecoder().decode(LinkRoutingConfiguration.self, from: data)
        cached = (data, decoded)
        return decoded
    }

    public func save(_ updated: LinkRoutingConfiguration, replacing previous: LinkRoutingConfiguration) -> Bool {
        guard configuration == previous, let data = try? JSONEncoder().encode(updated) else { return false }
        defaults.set(data, forKey: key)
        cached = (data, updated)
        return true
    }
}
