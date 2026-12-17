import AppKit
import NemoCore
import OSLog

extension Notification.Name {
    static let linkRoutingStatusChanged = Notification.Name("com.baral-labs.nemo.linkRoutingStatusChanged")
}

/// Entry point for web links. Picks the browser and profile from the routing rules, then opens the link.
@MainActor
final class LinkRouter {
    static let shared = LinkRouter(launcher: WorkspaceLinkLauncher())

    var openRoutingSettings: (() -> Void)?
    private(set) var lastError: String? {
        didSet { NotificationCenter.default.post(name: .linkRoutingStatusChanged, object: nil) }
    }

    private let launcher: any LinkBrowserLaunching
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "LinkRouting")
    private var queue: [(url: URL, sourceAppBundleID: String?)] = []
    private var isDraining = false

    init(launcher: any LinkBrowserLaunching) {
        self.launcher = launcher
    }

    var isDefaultBrowser: Bool {
        guard let url = URL(string: "https://example.com"),
              let appURL = NSWorkspace.shared.urlForApplication(toOpen: url),
              let bundleIdentifier = Bundle(url: appURL)?.bundleIdentifier else {
            return false
        }
        return bundleIdentifier == AppIdentity.bundleIdentifier
    }

    static var defaultBrowserSettingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.desktop")!
    }

    func openDefaultBrowserSettings() {
        if !NSWorkspace.shared.open(Self.defaultBrowserSettingsURL) {
            logger.error("Could not open Default Web Browser settings")
        }
    }

    /// Where a link from `sourceAppBundleID` would open, without opening it.
    func preview(
        _ url: URL,
        sourceAppBundleID: String? = nil,
        configuration: LinkRoutingConfiguration = Preferences.safariLinkRouting
    ) throws -> LinkRoute {
        try LinkRouteResolver.resolve(
            url,
            sourceAppBundleID: sourceAppBundleID,
            configuration: configuration,
            selfBundleID: AppIdentity.bundleIdentifier,
            launcher: launcher
        )
    }

    /// `sourceAppBundleID` is the app that sent the link, or `nil` when it is unknown.
    func handle(_ url: URL, sourceAppBundleID: String?) {
        queue.append((url, sourceAppBundleID))
        guard !isDraining else { return }
        isDraining = true
        Task { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        while !queue.isEmpty {
            let (url, sourceAppBundleID) = queue.removeFirst()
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
        isDraining = false
    }
}

/// Opens links with NSWorkspace. Chromium browsers get profile arguments, so this works whether or not they are running.
@MainActor
struct WorkspaceLinkLauncher: LinkBrowserLaunching {
    func isInstalled(bundleID: String) -> Bool {
        appURL(for: bundleID) != nil
    }

    func openChromium(bundleID: String, arguments: [String]) async throws {
        guard let appURL = appURL(for: bundleID) else { throw LinkRouteError.noBrowserAvailable }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.arguments = arguments
        _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
    }

    func openApp(bundleID: String, url: URL) async throws {
        guard let appURL = appURL(for: bundleID) else { throw LinkRouteError.noBrowserAvailable }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration)
    }

    func openSafari(profile: String?, url: URL) async throws {
        try await SafariLinkRoutingService.shared.open(url, profile: profile)
    }

    private func appURL(for bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }
}
