import Foundation

@MainActor
public protocol LinkBrowserLaunching {
    func applicationURL(for bundleID: String) -> URL?
    func openChromium(at application: URL, arguments: [String]) async throws
    func openApp(at application: URL, url: URL) async throws
    func openSafari(at application: URL, profile: String, defaultProfile: String, url: URL) async throws
}

/// The application URL and Safari default belong to the same snapshot as the selected target.
public struct LinkRoute: Sendable {
    public let target: LinkRoutingTarget
    public let fallbackNotice: String?
    fileprivate let application: URL
    fileprivate let safariDefault: String

    public var browserName: String { target.browser?.name ?? "another browser" }

    @MainActor
    public func open(_ url: URL, with launcher: any LinkBrowserLaunching) async throws {
        switch (target.kind, target.launchProfile) {
        case (.safari, let profile?):
            try await launcher.openSafari(at: application, profile: profile, defaultProfile: safariDefault, url: url)
        case (.chromium, let directory?):
            let arguments = ["--profile-directory=\(directory)", url.absoluteString]
            try await launcher.openChromium(at: application, arguments: arguments)
        default:
            try await launcher.openApp(at: application, url: url)
        }
    }
}

public enum LinkRouteError: LocalizedError, Equatable {
    case noBrowserAvailable

    public var errorDescription: String? {
        "Nemo couldn't find a browser to open this link. Install Safari, or choose an installed browser in Settings › Routing."
    }
}

extension LinkRoutingConfiguration {
    /// Try the matching rule, then the default, then Safari. Never send a link back to Nemo.
    @MainActor
    public func resolve(
        _ url: URL,
        sourceAppBundleID: String?,
        selfBundleID: String,
        launcher: any LinkBrowserLaunching
    ) throws -> LinkRoute {
        let requested = enabled ? target(for: url, sourceAppBundleID: sourceAppBundleID) : .safari()
        var problem: String?
        var tried: Set<String> = []
        for candidate in enabled ? [requested, defaultTarget, .safari()] : [requested] {
            let id = candidate.browserBundleID
            guard tried.insert(id.lowercased()).inserted else { continue }
            if id.caseInsensitiveCompare(selfBundleID) == .orderedSame {
                problem = problem ?? "Links can't be opened in Nemo itself."
                continue
            }
            guard let application = launcher.applicationURL(for: id) else {
                problem = problem ?? "\(candidate.browser?.name ?? "The selected app") isn't installed."
                continue
            }
            let name = candidate.browser?.name ?? "another browser"
            let safariDefault = defaultTarget.kind == .safari ? defaultTarget.profile : nil
            return LinkRoute(
                target: candidate,
                fallbackNotice: problem.map { "\($0) Nemo opened the link in \(name) instead." },
                application: application,
                safariDefault: safariDefault ?? Self.defaultProfile
            )
        }
        throw LinkRouteError.noBrowserAvailable
    }
}
