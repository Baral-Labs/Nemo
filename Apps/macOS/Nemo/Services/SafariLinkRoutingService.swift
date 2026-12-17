import AppKit
import ApplicationServices
import NemoCore
import OSLog

@MainActor
final class SafariLinkRoutingService {
    static let shared = SafariLinkRoutingService()

    enum RoutingError: LocalizedError {
        case appControlRequired
        case automationRequired
        case safariNotInstalled
        case profileNotFound(profile: String, available: [String])
        case scriptFailed(String)

        var errorDescription: String? {
            switch self {
            case .appControlRequired:
                return "Allow Nemo in Privacy & Security › \(PasteSimulator.profileControlPermissionName) to open links in Safari profiles. If Nemo already appears enabled after an update, remove it with “−” and add it again."
            case .automationRequired:
                return "Allow Nemo to control Safari in Privacy & Security › Automation."
            case .safariNotInstalled:
                return "Safari isn't available on this Mac."
            case .profileNotFound(let profile, let available):
                if available.isEmpty {
                    return "Safari does not have a profile named “\(profile)”. Create it in Safari › Settings › Profiles or update your rule."
                }
                return "Safari does not have a profile named “\(profile)”. Available profiles: \(available.joined(separator: ", "))."
            case .scriptFailed(let message):
                return "Safari could not open the selected profile: \(message)"
            }
        }
    }

    var openRoutingSettings: (() -> Void)?
    private(set) var lastError: String? {
        didSet { NotificationCenter.default.post(name: .safariLinkRoutingStatusChanged, object: nil) }
    }

    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "SafariLinkRouting")
    private let axQueue = DispatchQueue(label: "com.baral-labs.nemo.safari-ax", qos: .userInitiated)
    private var queue: [URL] = []
    private var isDraining = false

    private init() {}

    /// Runs a blocking AX operation on a dedicated serial queue rather than Swift's cooperative pool.
    private func runAX<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            axQueue.async {
                continuation.resume(returning: work())
            }
        }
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

    /// Discovers Safari profiles from Safari's File menu. When `launchIfNeeded` is `false` and
    /// Safari is not currently running, returns `nil` without launching Safari.
    func detectSafariProfiles(launchIfNeeded: Bool = true) async throws -> [String]? {
        guard let safariURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
            throw RoutingError.safariNotInstalled
        }
        let safariApp: NSRunningApplication
        let wasAlreadyRunning: Bool
        if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari")
            .first(where: { !$0.isTerminated }) {
            safariApp = existing
            wasAlreadyRunning = true
        } else if launchIfNeeded {
            safariApp = try await ensureSafariRunning(at: safariURL, activates: false)
            wasAlreadyRunning = false
        } else {
            return nil
        }

        let pid = safariApp.processIdentifier
        var lastUnavailableReason: String?
        var defaultWindowConfirmations = 0
        // If Safari just launched, wait a few retries before concluding there are no named profiles.
        let requiredDefaultConfirmations = wasAlreadyRunning ? 2 : 6

        for attempt in 0..<15 {
            let result = await runAX {
                SafariAXDriver.discoverProfiles(pid: pid)
            }
            switch result {
            case .namedProfiles(let profiles):
                return profiles
            case .defaultWindowOnly:
                defaultWindowConfirmations += 1
                if defaultWindowConfirmations >= requiredDefaultConfirmations {
                    return [LinkRoutingConfiguration.defaultProfile]
                }
                if attempt < 14 {
                    try? await Task.sleep(for: .milliseconds(150))
                }
            case .permissionDenied:
                throw RoutingError.appControlRequired
            case .unavailable(let reason):
                lastUnavailableReason = reason
                if attempt < 14 {
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
        }
        if defaultWindowConfirmations > 0 {
            return [LinkRoutingConfiguration.defaultProfile]
        }
        throw RoutingError.scriptFailed(lastUnavailableReason ?? "Safari's profile menu did not respond.")
    }

    /// Creates Nemo's Safari Automation entry by making one read-only Apple Event. macOS only
    /// lists target apps after the owning app has actually attempted to control them.
    func requestSafariAutomationAccess() async {
        _ = await AppleScriptRunner.run(#"tell application "Safari" to get name"#, timeout: 4)
        NSWorkspace.shared.open(AppPermission.automation.settingsURL)
    }

    func handle(_ url: URL) {
        queue.append(url)
        guard !isDraining else { return }
        isDraining = true
        Task { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        while !queue.isEmpty {
            let url = queue.removeFirst()
            do {
                try await open(url)
                lastError = nil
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

    private func open(_ url: URL) async throws {
        let configuration = Preferences.safariLinkRouting
        guard configuration.enabled else {
            try await openInSafari(url)
            return
        }
        guard let safariURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
            throw RoutingError.safariNotInstalled
        }

        let safariApp = try await ensureSafariRunning(at: safariURL, activates: true)
        safariApp.activate()

        let profile = configuration.target(for: url).profile ?? LinkRoutingConfiguration.defaultProfile
        let defaultProfile = configuration.defaultTarget.profile ?? LinkRoutingConfiguration.defaultProfile
        let pid = safariApp.processIdentifier

        let preparation = await prepareProfileWindowWithRetry(
            pid: pid,
            profile: profile,
            defaultProfile: defaultProfile
        )

        let preferredWindowTitle: String
        switch preparation {
        case .reusedExistingWindow(let title):
            preferredWindowTitle = title
            try? await Task.sleep(for: .milliseconds(80))
        case .triggeredNewWindow(let previousCount, let previousFrontTitle):
            await waitForNewWindow(pid: pid, previousCount: previousCount, previousFrontTitle: previousFrontTitle)
            preferredWindowTitle = ""
            try? await Task.sleep(for: .milliseconds(120))
        case .permissionDenied:
            PasteSimulator.requestAppControlAccess()
            throw RoutingError.appControlRequired
        case .profileNotFound(let available):
            throw RoutingError.profileNotFound(profile: profile, available: available)
        case .menuUnavailable(let reason), .failed(let reason):
            if !PasteSimulator.canControlProfileWindows {
                PasteSimulator.requestAppControlAccess()
                throw RoutingError.appControlRequired
            }
            throw RoutingError.scriptFailed(reason)
        }

        let result = await AppleScriptRunner.run(
            Self.openURLScript,
            arguments: [url.absoluteString, preferredWindowTitle],
            timeout: 12
        )
        if case .failure(let message) = result {
            if message.contains("-1743") || message.localizedCaseInsensitiveContains("not authorized to send apple events") {
                throw RoutingError.automationRequired
            }
            throw RoutingError.scriptFailed(message)
        }
    }

    private func ensureSafariRunning(
        at safariURL: URL,
        activates: Bool
    ) async throws -> NSRunningApplication {
        if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari")
            .first(where: { !$0.isTerminated }) {
            return existing
        }
        let openConfig = NSWorkspace.OpenConfiguration()
        openConfig.activates = activates
        let launched = try await NSWorkspace.shared.openApplication(at: safariURL, configuration: openConfig)
        for _ in 0..<40 where !launched.isFinishedLaunching {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return launched
    }

    private func prepareProfileWindowWithRetry(
        pid: pid_t,
        profile: String,
        defaultProfile: String
    ) async -> SafariAXDriver.Result {
        var lastResult: SafariAXDriver.Result = .failed("Safari's menu bar did not respond.")
        // Safari can take a brief moment after launch before its AX menu bar is populated.
        for attempt in 0..<15 {
            let result = await runAX {
                SafariAXDriver.prepareWindow(pid: pid, profile: profile, defaultProfile: defaultProfile)
            }
            switch result {
            case .reusedExistingWindow, .triggeredNewWindow, .permissionDenied, .profileNotFound:
                return result
            case .menuUnavailable(let reason):
                lastResult = .failed(reason)
                if attempt < 14 {
                    try? await Task.sleep(for: .milliseconds(150))
                }
            case .failed:
                return result
            }
        }
        return lastResult
    }

    private func waitForNewWindow(pid: pid_t, previousCount: Int, previousFrontTitle: String?) async {
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(50))
            let snapshot = await runAX { SafariAXDriver.windowSnapshot(pid: pid) }
            if snapshot.standardCount > previousCount {
                return
            }
            if let currentFront = snapshot.frontTitle,
               !currentFront.isEmpty,
               currentFront != previousFrontTitle {
                return
            }
        }
    }

    private func openInSafari(_ url: URL) async throws {
        guard let safariURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
            throw RoutingError.safariNotInstalled
        }
        let openConfig = NSWorkspace.OpenConfiguration()
        openConfig.activates = true
        try await NSWorkspace.shared.open([url], withApplicationAt: safariURL, configuration: openConfig)
    }

    private static let openURLScript = #"""
    on run argv
        set targetURL to item 1 of argv
        set preferredTitle to item 2 of argv

        tell application "Safari"
            activate
            repeat 30 times
                if (count of windows) > 0 then exit repeat
                delay 0.1
            end repeat

            if (count of windows) is 0 then
                make new document with properties {URL:targetURL}
                return
            end if

            set targetWindow to missing value
            if preferredTitle is not "" then
                repeat with candidate in every window
                    try
                        if (name of candidate) is preferredTitle then
                            set targetWindow to candidate
                            exit repeat
                        end if
                    end try
                end repeat
            end if

            if targetWindow is missing value then
                set targetWindow to front window
            end if

            tell targetWindow
                set currentURL to ""
                try
                    set currentURL to URL of current tab
                end try
                if currentURL is missing value or currentURL is "" or currentURL starts with "favorites://" or currentURL starts with "topsites://" then
                    try
                        set URL of current tab to targetURL
                    on error
                        set newTab to make new tab at end of tabs with properties {URL:targetURL}
                        set current tab to newTab
                    end try
                else
                    set newTab to make new tab at end of tabs with properties {URL:targetURL}
                    set current tab to newTab
                end if
            end tell
        end tell
    end run
    """#
}

extension Notification.Name {
    static let safariLinkRoutingStatusChanged = Notification.Name("com.baral-labs.nemo.safariLinkRoutingStatusChanged")
}

/// Runs in-process Accessibility operations against Safari so Nemo uses its own System & App
/// Protection Override / Accessibility grant directly without relying on System Events UI scripting.
private enum SafariAXDriver {
    struct WindowSnapshot: Sendable {
        let standardCount: Int
        let frontTitle: String?
    }

    enum Result: Sendable {
        case reusedExistingWindow(title: String)
        case triggeredNewWindow(previousCount: Int, previousFrontTitle: String?)
        case permissionDenied
        case profileNotFound(available: [String])
        case menuUnavailable(String)
        case failed(String)
    }

    enum ProfileDiscoveryResult: Sendable {
        case namedProfiles([String])
        case defaultWindowOnly
        case permissionDenied
        case unavailable(String)
    }

    static func windowSnapshot(pid: pid_t) -> WindowSnapshot {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2.0)
        let (windows, _) = readWindows(of: app)
        return WindowSnapshot(
            standardCount: windows.filter(isStandardWindow).count,
            frontTitle: frontWindowTitle(of: app)
        )
    }

    static func discoverProfiles(pid: pid_t) -> ProfileDiscoveryResult {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2.0)

        var barRef: CFTypeRef?
        let barError = AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef)
        if barError == .apiDisabled {
            return .permissionDenied
        }
        guard barError == .success,
              let barRef,
              CFGetTypeID(barRef) == AXUIElementGetTypeID() else {
            return .unavailable("Could not read Safari's menu bar (AXError \(barError.rawValue)).")
        }

        let candidates = collectFileMenuCandidates(from: barRef as! AXUIElement)
        guard !candidates.isEmpty else {
            return .unavailable("Safari's File menu has no readable items yet.")
        }
        let profiles = SafariProfileMatcher.availableProfiles(in: candidates.map(\.candidate))
        if !profiles.isEmpty {
            return .namedProfiles(profiles)
        }
        let hasDefaultNewWindow = candidates.contains {
            !$0.candidate.isInNewWindowSubmenu &&
                $0.candidate.title.caseInsensitiveCompare("New Window") == .orderedSame
        }
        if hasDefaultNewWindow {
            return .defaultWindowOnly
        }
        return .unavailable("Safari's File menu did not list any profile window items.")
    }

    static func prepareWindow(pid: pid_t, profile: String, defaultProfile: String) -> Result {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2.0)

        let (windows, windowsError) = readWindows(of: app)
        if windowsError == .apiDisabled {
            return .permissionDenied
        }
        let standardWindows = windows.filter(isStandardWindow)
        let windowTitles = standardWindows.map { string($0, kAXTitleAttribute) }

        // Read Safari's File menu up front so we know the full set of named profiles when matching
        // unprefixed default-profile windows, and have the menu items ready if we need a new window.
        var barRef: CFTypeRef?
        let barError = AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef)
        if barError == .apiDisabled {
            return .permissionDenied
        }
        let candidates: [MenuEntry]
        if barError == .success, let barRef, CFGetTypeID(barRef) == AXUIElementGetTypeID() {
            candidates = collectFileMenuCandidates(from: barRef as! AXUIElement)
        } else {
            candidates = []
        }
        let knownProfiles = SafariProfileMatcher.availableProfiles(in: candidates.map(\.candidate))

        // 1. Reuse an already-open Safari window for the requested profile.
        if let matchIndex = SafariProfileMatcher.bestMatchingWindowIndex(
            titles: windowTitles,
            profile: profile,
            defaultProfile: defaultProfile,
            knownProfiles: knownProfiles
        ) {
            let window = standardWindows[matchIndex]
            let title = windowTitles[matchIndex]
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, window)
            return .reusedExistingWindow(title: title)
        }

        // 2. Otherwise open a new window in that profile from Safari's File menu.
        guard barError == .success else {
            return .menuUnavailable("Could not read Safari's menu bar (AXError \(barError.rawValue)).")
        }
        guard !candidates.isEmpty else {
            return .menuUnavailable("Safari's File menu has no readable items yet.")
        }

        let match = SafariProfileMatcher.matchMenuItem(
            in: candidates.map(\.candidate),
            profile: profile,
            defaultProfile: defaultProfile
        )
        switch match {
        case .notFound(let available):
            return .profileNotFound(available: available)
        case .matched(let index):
            let previousCount = standardWindows.count
            let previousFrontTitle = frontWindowTitle(of: app)
            let target = candidates[index]
            let pressError = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
            if pressError == .apiDisabled {
                return .permissionDenied
            }
            guard pressError == .success else {
                return .failed("Could not trigger “\(target.candidate.title)” in Safari (AXError \(pressError.rawValue)).")
            }
            return .triggeredNewWindow(previousCount: previousCount, previousFrontTitle: previousFrontTitle)
        }
    }

    private struct MenuEntry {
        let candidate: SafariProfileMatcher.MenuCandidate
        let element: AXUIElement
    }

    private static func collectFileMenuCandidates(from menuBar: AXUIElement) -> [MenuEntry] {
        let topItems = children(menuBar)
        guard !topItems.isEmpty else { return [] }

        let fileBarItem = topItems.first {
            string($0, kAXTitleAttribute).caseInsensitiveCompare("File") == .orderedSame
        } ?? (topItems.count > 2 ? topItems[2] : topItems.first)
        guard let fileBarItem, let fileMenu = firstMenuChild(of: fileBarItem) else { return [] }

        var entries: [MenuEntry] = []
        for item in children(fileMenu) {
            let title = string(item, kAXTitleAttribute)
            guard !title.isEmpty else { continue }
            if let submenu = firstMenuChild(of: item) {
                let lower = title.lowercased()
                if lower == "new window" || lower.hasPrefix("new ") {
                    for subItem in children(submenu) {
                        let subTitle = string(subItem, kAXTitleAttribute)
                        guard !subTitle.isEmpty else { continue }
                        entries.append(MenuEntry(
                            candidate: .init(title: subTitle, isInNewWindowSubmenu: true),
                            element: subItem
                        ))
                    }
                }
            } else {
                entries.append(MenuEntry(
                    candidate: .init(title: title, isInNewWindowSubmenu: false),
                    element: item
                ))
            }
        }
        return entries
    }

    private static func readWindows(of app: AXUIElement) -> ([AXUIElement], AXError) {
        var ref: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref)
        guard error == .success, let list = ref as? [AXUIElement] else { return ([], error) }
        return (list, .success)
    }

    private static func frontWindowTitle(of app: AXUIElement) -> String? {
        if let focused = element(app, kAXFocusedWindowAttribute) {
            let title = string(focused, kAXTitleAttribute)
            if !title.isEmpty { return title }
        }
        let (windows, _) = readWindows(of: app)
        return windows.first(where: isStandardWindow).map { string($0, kAXTitleAttribute) }
    }

    private static func isStandardWindow(_ window: AXUIElement) -> Bool {
        let subrole = string(window, kAXSubroleAttribute)
        return subrole.isEmpty || subrole == (kAXStandardWindowSubrole as String)
    }

    private static func firstMenuChild(of element: AXUIElement) -> AXUIElement? {
        children(element).first { string($0, kAXRoleAttribute) == (kAXMenuRole as String) }
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let ref = value(element, attribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String {
        ((value(element, attribute) as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
