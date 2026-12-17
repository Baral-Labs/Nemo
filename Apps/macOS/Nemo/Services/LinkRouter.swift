import AppKit
import NemoCore
import Observation
import OSLog

/// Entry point for web links. Picks the browser and profile from the routing rules, then opens the link.
@MainActor @Observable
final class LinkRouter {
    static let shared = LinkRouter()

    var openRoutingSettings: (() -> Void)?
    private(set) var lastError: String?

    private let launcher = WorkspaceLinkLauncher()
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "LinkRouting")
    @ObservationIgnored private var queue: [(url: URL, sourceAppBundleID: String?)] = []

    private init() {}

    var isDefaultBrowser: Bool {
        guard let url = URL(string: "https://example.com"),
              let appURL = NSWorkspace.shared.urlForApplication(toOpen: url),
              let bundleIdentifier = Bundle(url: appURL)?.bundleIdentifier else {
            return false
        }
        return bundleIdentifier == AppIdentity.bundleIdentifier
    }

    func openDefaultBrowserSettings() {
        if !NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.desktop")!) {
            logger.error("Could not open Default Web Browser settings")
        }
    }

    /// Where a link from `sourceAppBundleID` would open, without opening it.
    func preview(
        _ url: URL,
        sourceAppBundleID: String? = nil,
        configuration: LinkRoutingConfiguration = Preferences.linkRouting.configuration ?? LinkRoutingConfiguration()
    ) throws -> LinkRoute {
        try configuration.resolve(
            url,
            sourceAppBundleID: sourceAppBundleID,
            selfBundleID: AppIdentity.bundleIdentifier,
            launcher: launcher
        )
    }

    /// `sourceAppBundleID` is the app that sent the link, or `nil` when it is unknown.
    func handle(_ url: URL, sourceAppBundleID: String?) {
        queue.append((url, sourceAppBundleID))
        if queue.count == 1 { Task { await drain() } }
    }

    private func drain() async {
        // Keep the current link in the queue across awaits so a reentrant handle() only appends.
        var index = 0
        while index < queue.count {
            let (url, sourceAppBundleID) = queue[index]
            index += 1
            do {
                let route = try preview(url, sourceAppBundleID: sourceAppBundleID)
                try await route.open(url, with: launcher)
                lastError = route.fallbackNotice
                if let notice = route.fallbackNotice {
                    HUD.show(notice, symbol: "arrow.triangle.branch", duration: 5)
                }
            } catch {
                let message = error.localizedDescription
                lastError = message
                logger.error("Could not route \(url.absoluteString, privacy: .private(mask: .hash)): \(message, privacy: .public)")
                HUD.show(message, symbol: "exclamationmark.triangle.fill", duration: 5)
                openRoutingSettings?()
            }
        }
        queue.removeAll()
    }
}

@MainActor
private struct WorkspaceLinkLauncher: LinkBrowserLaunching {
    func applicationURL(for bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    func openChromium(at application: URL, arguments: [String]) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        // Launch Services only passes arguments to a new process. Chromium forwards them
        // to its existing browser process when the browser is already running.
        configuration.createsNewApplicationInstance = true
        configuration.arguments = arguments
        _ = try await NSWorkspace.shared.openApplication(at: application, configuration: configuration)
    }

    func openApp(at application: URL, url: URL) async throws {
        try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init())
    }

    func openSafari(at application: URL, profile: String, defaultProfile: String, url: URL) async throws {
        try await SafariLinkRoutingService.shared.open(url, at: application, profile: profile, defaultProfile: defaultProfile)
    }
}
