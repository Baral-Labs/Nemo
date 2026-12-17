import AppKit
import ApplicationServices
import NemoCore

/// Drives Safari for link routing: named profile windows, profile discovery and Safari permissions.
/// `LinkRouter` decides when a link goes to Safari.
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

    private let driver = SafariAXDriver()

    private init() {}

    private var runningSafari: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: LinkRoutingBrowser.safariBundleID)
            .first { !$0.isTerminated }
    }

    /// Discovers Safari profiles from Safari's File menu. When `launchIfNeeded` is `false` and
    /// Safari is not currently running, returns `nil` without launching Safari.
    func detectSafariProfiles(launchIfNeeded: Bool) async throws -> [String]? {
        let safariApp: NSRunningApplication
        let requiredDefaultConfirmations: Int
        if let existing = runningSafari {
            safariApp = existing
            requiredDefaultConfirmations = 2
        } else {
            guard launchIfNeeded else { return nil }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: LinkRoutingBrowser.safariBundleID) else {
                throw RoutingError.safariNotInstalled
            }
            safariApp = try await launchSafari(at: url, activates: false)
            // Safari can briefly report only a default window while starting up.
            requiredDefaultConfirmations = 6
        }

        let pid = safariApp.processIdentifier
        var lastUnavailableReason: String?
        var defaultWindowConfirmations = 0

        for attempt in 0..<15 {
            try Task.checkCancellation()
            switch await driver.discoverProfiles(pid: pid) {
            case .namedProfiles(let profiles):
                return profiles
            case .defaultWindowOnly:
                defaultWindowConfirmations += 1
                if defaultWindowConfirmations >= requiredDefaultConfirmations {
                    return [LinkRoutingConfiguration.defaultProfile]
                }
            case .permissionDenied:
                throw RoutingError.appControlRequired
            case .unavailable(let reason):
                lastUnavailableReason = reason
            }
            if attempt < 14 { try await Task.sleep(for: .milliseconds(150)) }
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

    func open(_ url: URL, at safariURL: URL, profile: String, defaultProfile: String) async throws {
        let safariApp: NSRunningApplication
        if let existing = runningSafari {
            safariApp = existing
        } else {
            safariApp = try await launchSafari(at: safariURL, activates: true)
        }
        safariApp.activate()
        let pid = safariApp.processIdentifier

        let preparation = await prepareProfileWindowWithRetry(
            pid: pid,
            profile: profile,
            defaultProfile: defaultProfile
        )

        let preferredWindowTitle: String
        switch preparation {
        case .reusedExistingWindow(let title, let alreadyFocused):
            preferredWindowTitle = title
            if !alreadyFocused { try? await Task.sleep(for: .milliseconds(80)) }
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

    private func launchSafari(
        at safariURL: URL,
        activates: Bool
    ) async throws -> NSRunningApplication {
        let openConfig = NSWorkspace.OpenConfiguration()
        openConfig.activates = activates
        let launched = try await NSWorkspace.shared.openApplication(at: safariURL, configuration: openConfig)
        for _ in 0..<40 where !launched.isFinishedLaunching {
            try await Task.sleep(for: .milliseconds(100))
        }
        return launched
    }

    private func prepareProfileWindowWithRetry(
        pid: pid_t,
        profile: String,
        defaultProfile: String
    ) async -> SafariAXDriver.Result {
        // Safari can take a brief moment after launch before its AX menu bar is populated.
        var result = await driver.prepareWindow(pid: pid, profile: profile, defaultProfile: defaultProfile)
        for _ in 0..<14 {
            guard case .menuUnavailable = result else { break }
            try? await Task.sleep(for: .milliseconds(150))
            result = await driver.prepareWindow(pid: pid, profile: profile, defaultProfile: defaultProfile)
        }
        return result
    }

    private func waitForNewWindow(pid: pid_t, previousCount: Int, previousFrontTitle: String?) async {
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(50))
            let snapshot = await driver.windowSnapshot(pid: pid)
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

/// Runs in-process Accessibility operations against Safari so Nemo uses its own System & App
/// Protection Override / Accessibility grant directly without relying on System Events UI scripting.
private actor SafariAXDriver {
    // Blocking Accessibility calls and their state stay on one queue, off the cooperative pool.
    private let queue = DispatchSerialQueue(label: "com.baral-labs.nemo.safari-ax", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    struct WindowSnapshot: Sendable {
        let standardCount: Int
        let frontTitle: String?
    }

    enum Result: Sendable {
        case reusedExistingWindow(title: String, alreadyFocused: Bool)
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

    func windowSnapshot(pid: pid_t) -> WindowSnapshot {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2.0)
        let (windows, _) = readWindows(of: app)
        return WindowSnapshot(
            standardCount: windows.filter(isStandardWindow).count,
            frontTitle: frontWindowTitle(of: app)
        )
    }

    func discoverProfiles(pid: pid_t) -> ProfileDiscoveryResult {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2.0)
        do {
            let menu = try readMenu(of: app)
            if !menu.names.isEmpty { return .namedProfiles(menu.names) }
            if menu.candidates.contains(where: \.isDefaultWindow) {
                return .defaultWindowOnly
            }
            return .unavailable("Safari's File menu did not list any profile window items.")
        } catch {
            switch error {
            case .permissionDenied: return .permissionDenied
            case .unavailable(let reason): return .unavailable(reason)
            }
        }
    }

    func prepareWindow(pid: pid_t, profile: String, defaultProfile: String) -> Result {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2.0)

        let (windows, windowsError) = readWindows(of: app)
        if windowsError == .apiDisabled {
            return .permissionDenied
        }
        let standardWindows = windows.filter(isStandardWindow)
        let windowTitles = standardWindows.map { string($0, kAXTitleAttribute) }

        func reuseWindow(knownProfiles: [String]) -> Result? {
            guard let index = SafariProfileMatcher.bestMatchingWindowIndex(
                titles: windowTitles, profile: profile, defaultProfile: defaultProfile, knownProfiles: knownProfiles
            ) else { return nil }
            let window = standardWindows[index]
            let focused = element(app, kAXFocusedWindowAttribute).map { CFEqual($0, window) } ?? false
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, window)
            return .reusedExistingWindow(title: windowTitles[index], alreadyFocused: focused)
        }

        // Explicit matches need no menu scan. A renamed profile can keep the same AX window,
        // so only infer an unprefixed default window from the current menu.
        if let result = reuseWindow(knownProfiles: []) { return result }

        let menu: ProfileMenu
        do {
            menu = try readMenu(of: app)
        } catch {
            switch error {
            case .permissionDenied: return .permissionDenied
            case .unavailable(let reason): return .menuUnavailable(reason)
            }
        }
        if !menu.names.isEmpty, let result = reuseWindow(knownProfiles: menu.names) {
            return result
        }

        let match = SafariProfileMatcher.matchMenuItem(
            in: menu.candidates,
            profile: profile,
            defaultProfile: defaultProfile
        )
        switch match {
        case .notFound(let available):
            return .profileNotFound(available: available)
        case .matched(let index):
            let previousCount = standardWindows.count
            let previousFrontTitle = frontWindowTitle(of: app)
            let target = menu.entries[index]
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

    private struct ProfileMenu {
        let entries: [MenuEntry]
        let candidates: [SafariProfileMatcher.MenuCandidate]
        let names: [String]
    }

    private enum MenuError: Error {
        case permissionDenied
        case unavailable(String)
    }

    private func readMenu(of app: AXUIElement) throws(MenuError) -> ProfileMenu {
        var bar: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar)
        if error == .apiDisabled { throw .permissionDenied }
        guard error == .success, let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else {
            throw .unavailable("Could not read Safari's menu bar (AXError \(error.rawValue)).")
        }
        let entries = collectFileMenuCandidates(from: bar as! AXUIElement)
        guard !entries.isEmpty else { throw .unavailable("Safari's File menu has no readable items yet.") }
        let candidates = entries.map(\.candidate)
        let names = SafariProfileMatcher.availableProfiles(in: candidates)
        return ProfileMenu(entries: entries, candidates: candidates, names: names)
    }

    private func collectFileMenuCandidates(from menuBar: AXUIElement) -> [MenuEntry] {
        let topItems = children(menuBar)
        guard !topItems.isEmpty else { return [] }

        let fileBarItem = topItems.first {
            string($0, kAXTitleAttribute).caseInsensitiveCompare("File") == .orderedSame
        } ?? (topItems.count > 2 ? topItems[2] : topItems.first)
        guard let fileBarItem, let fileMenu = firstMenuChild(of: fileBarItem) else { return [] }

        var entries: [MenuEntry] = []
        for item in children(fileMenu) {
            let title = string(item, kAXTitleAttribute)
            guard title.lowercased().hasPrefix("new ") else { continue }
            if let submenu = firstMenuChild(of: item) {
                for subItem in children(submenu) {
                    let subTitle = string(subItem, kAXTitleAttribute)
                    guard !subTitle.isEmpty else { continue }
                    entries.append(MenuEntry(
                        candidate: .init(title: subTitle, isInNewWindowSubmenu: true),
                        element: subItem
                    ))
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

    private func readWindows(of app: AXUIElement) -> ([AXUIElement], AXError) {
        var ref: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref)
        guard error == .success, let list = ref as? [AXUIElement] else { return ([], error) }
        return (list, .success)
    }

    private func frontWindowTitle(of app: AXUIElement) -> String? {
        if let focused = element(app, kAXFocusedWindowAttribute) {
            let title = string(focused, kAXTitleAttribute)
            if !title.isEmpty { return title }
        }
        let (windows, _) = readWindows(of: app)
        return windows.first(where: isStandardWindow).map { string($0, kAXTitleAttribute) }
    }

    private func isStandardWindow(_ window: AXUIElement) -> Bool {
        let subrole = string(window, kAXSubroleAttribute)
        return subrole.isEmpty || subrole == (kAXStandardWindowSubrole as String)
    }

    private func firstMenuChild(of element: AXUIElement) -> AXUIElement? {
        children(element).first { string($0, kAXRoleAttribute) == (kAXMenuRole as String) }
    }

    private func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref
    }

    private func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let ref = value(element, attribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String {
        ((value(element, attribute) as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
