import Foundation

/// Opens a routed link in a browser. The app implements this with NSWorkspace and Safari; tests inject a fake.
@MainActor
public protocol LinkBrowserLaunching {
    func isInstalled(bundleID: String) -> Bool
    /// Launches a Chromium-family browser with command-line arguments. Works whether or not it is running.
    func openChromium(bundleID: String, arguments: [String]) async throws
    /// Hands the link to an app that has no profile support.
    func openApp(bundleID: String, url: URL) async throws
    /// Opens the link in Safari. A `nil` profile opens it in Safari's current window.
    func openSafari(profile: String?, url: URL) async throws
}

/// A link's resolved destination, before anything is launched.
public struct LinkRoute: Equatable, Sendable {
    public let plan: LinkLaunchPlan
    public let browserName: String
    /// Why the link went somewhere other than the matching rule's target, in plain language. `nil` when there was no fallback.
    public let fallbackNotice: String?

    public init(plan: LinkLaunchPlan, browserName: String, fallbackNotice: String? = nil) {
        self.plan = plan
        self.browserName = browserName
        self.fallbackNotice = fallbackNotice
    }

    @MainActor
    public func open(_ url: URL, with launcher: any LinkBrowserLaunching) async throws {
        switch plan {
        case .safari(let profile):
            try await launcher.openSafari(profile: profile, url: url)
        case .chromium(let bundleID, let profileDirectory):
            try await launcher.openChromium(
                bundleID: bundleID,
                arguments: Self.chromiumArguments(profileDirectory: profileDirectory, url: url)
            )
        case .app(let bundleID):
            try await launcher.openApp(bundleID: bundleID, url: url)
        }
    }

    /// Arguments that select a Chromium profile directory and open the link in it.
    public static func chromiumArguments(profileDirectory: String, url: URL) -> [String] {
        ["--profile-directory=\(profileDirectory)", url.absoluteString]
    }
}

public enum LinkRouteError: LocalizedError, Equatable {
    case noBrowserAvailable

    public var errorDescription: String? {
        switch self {
        case .noBrowserAvailable:
            "Nemo couldn't find a browser to open this link. Install Safari, or choose an installed browser in Settings › Routing."
        }
    }
}

public enum LinkRouteResolver {
    /// Chooses the browser and profile for `url`. If the rule's browser is missing or is Nemo itself, uses the
    /// default target, then Safari. Throws only when no browser at all can open the link.
    @MainActor
    public static func resolve(
        _ url: URL,
        sourceAppBundleID: String?,
        configuration: LinkRoutingConfiguration,
        selfBundleID: String,
        launcher: any LinkBrowserLaunching
    ) throws -> LinkRoute {
        let requested = configuration.enabled
            ? configuration.target(for: url, sourceAppBundleID: sourceAppBundleID)
            : .safari()
        var candidates = [requested]
        if configuration.enabled {
            candidates.append(configuration.defaultTarget)
        }
        candidates.append(.safari())

        var firstProblem: String?
        for (index, candidate) in candidates.enumerated() {
            if let problem = unusableReason(for: candidate.browserBundleID, selfBundleID: selfBundleID, launcher: launcher) {
                firstProblem = firstProblem ?? problem
                continue
            }
            let name = LinkRoutingBrowsers.name(forBundleID: candidate.browserBundleID) ?? "another browser"
            let notice = index == 0 ? nil : "\(firstProblem ?? "") Nemo opened the link in \(name) instead."
            return LinkRoute(
                plan: LinkLaunchPlan(
                    target: candidate,
                    installedKind: LinkRoutingBrowsers.kind(forBundleID: candidate.browserBundleID)
                ),
                browserName: name,
                fallbackNotice: notice
            )
        }
        throw LinkRouteError.noBrowserAvailable
    }

    @MainActor
    private static func unusableReason(for bundleID: String, selfBundleID: String, launcher: any LinkBrowserLaunching) -> String? {
        if bundleID.caseInsensitiveCompare(selfBundleID) == .orderedSame {
            return "Links can't be opened in Nemo itself."
        }
        if !launcher.isInstalled(bundleID: bundleID) {
            let name = LinkRoutingBrowsers.name(forBundleID: bundleID) ?? "The selected app"
            return "\(name) isn't installed."
        }
        return nil
    }
}
