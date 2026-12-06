import AppKit
import Observation
import OSLog
import UserNotifications
import NemoCore

/// Focus preferences, stored under their own keys so they don't touch the shared preference files.
enum FocusSettings {
    static let blockedAppsKey = "nemo.focus.blockedApps"
    static let blockedSitesKey = "nemo.focus.blockedSites"
    static let defaultMinutesKey = "nemo.focus.defaultMinutes"

    static var blockedApps: [String] {
        get { UserDefaults.standard.stringArray(forKey: blockedAppsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: blockedAppsKey) }
    }

    static var blockedSites: [String] {
        get { UserDefaults.standard.stringArray(forKey: blockedSitesKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: blockedSitesKey) }
    }

    static var defaultMinutes: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: defaultMinutesKey)
            return value > 0 ? value : 25
        }
        set { UserDefaults.standard.set(newValue, forKey: defaultMinutesKey) }
    }
}

/// A focus session: blocks chosen apps (by hiding or quitting them) and websites (by closing the tab) until it
/// ends. The session is saved, so it survives relaunch, and always ends at its end date.
@MainActor
@Observable
final class FocusService: StatusContributor {
    static let shared = FocusService()
    nonisolated static let notificationPrefix = "nemo.focus."

    struct BlockedPage: Identifiable, Equatable {
        let id = UUID()
        let url: String
        let domain: String
        let date: Date
    }

    private(set) var tracker = FocusTracker()
    /// Browsers that refused Nemo's Apple Events during this session, so site blocking can't work in them.
    private(set) var deniedBrowsers: [String] = []
    private(set) var recentlyBlocked: [BlockedPage] = []
    @ObservationIgnored var openFocusSettings: (() -> Void)?

    @ObservationIgnored private let store = JSONFileStore<FocusTracker>(url: AppPaths.supportDirectory.appending(path: "focus-session.json"))
    @ObservationIgnored private var endTimer: Timer?
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var pollInFlight = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var preferencesObserver: (any NSObjectProtocol)?
    var hasEndTimer: Bool { endTimer?.isValid == true }
    var hasPollTimer: Bool { pollTimer?.isValid == true }
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Focus")

    var session: FocusSession? { tracker.session }
    var isActive: Bool { tracker.isActive(at: .now) }

    func start() {
        tracker = store.load() ?? FocusTracker()
        if tracker.session != nil {
            if tracker.isActive(at: .now) {
                beginEnforcing(hideRunning: false)
            } else {
                // The end notification was scheduled when the session began, so nothing more to announce.
                tracker.end()
                save()
            }
        }
        StatusItemCoordinator.shared.update()
    }

    // MARK: Commands

    @discardableResult
    func startSession(seconds: TimeInterval) -> Bool {
        guard let session = tracker.start(seconds: seconds, now: .now) else { return false }
        save()
        deniedBrowsers = []
        recentlyBlocked = []
        scheduleEnd(for: session)
        beginEnforcing(hideRunning: true)
        scheduleEndNotification(for: session)
        HUD.show("Focus started · \(DurationFormatter.spoken(seconds))", symbol: "moon.fill")
        StatusItemCoordinator.shared.update()
        return true
    }

    func endSession() {
        guard tracker.end() != nil else { return }
        finishSession(announce: "Focus ended")
    }

    private func expireIfNeeded() {
        guard tracker.expire(at: .now) != nil else { return }
        finishSession(announce: "Focus session finished")
    }

    private func finishSession(announce message: String) {
        save()
        stopEnforcing()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notificationPrefix + "end"])
        HUD.show(message, symbol: "moon.fill")
        StatusItemCoordinator.shared.update()
    }

    private func save() {
        if tracker.session == nil { store.remove() } else { store.save(tracker) }
    }

    // MARK: Expiry

    private func scheduleEnd(for session: FocusSession) {
        endTimer?.invalidate()
        let timer = Timer(timeInterval: max(0.05, session.endsAt.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.expireIfNeeded() }
        }
        RunLoop.main.add(timer, forMode: .common)
        endTimer = timer
    }

    private func scheduleEndNotification(for session: FocusSession) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "Focus session finished"
        content.body = "\(DurationFormatter.spoken(session.plannedDuration)) of focus complete."
        content.sound = .default
        let request = UNNotificationRequest(identifier: Self.notificationPrefix + "end", content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, session.remaining(at: .now)), repeats: false))
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    // MARK: Enforcement

    private var ownBundleID: String? { Bundle.main.bundleIdentifier }

    private func beginEnforcing(hideRunning: Bool) {
        if let session = tracker.session, endTimer == nil || !(endTimer?.isValid ?? false) { scheduleEnd(for: session) }
        stopObserversAndPolling()
        let center = NSWorkspace.shared.notificationCenter
        if wakeObserver == nil {
            wakeObserver = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.expireIfNeeded() }
            }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    guard let app else { return }
                    self?.enforce(app, terminate: true)
                    // A browser coming to the front is checked straight away rather than on the next poll.
                    if name == NSWorkspace.didActivateApplicationNotification { self?.pollBrowsers(force: true) }
                }
            })
        }
        if hideRunning {
            for app in NSWorkspace.shared.runningApplications { enforce(app, terminate: false) }
        }
        preferencesObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateBrowserPolling() }
        }
        updateBrowserPolling()
        pollBrowsers()
    }

    private func updateBrowserPolling() {
        guard isActive, !FocusSettings.blockedSites.isEmpty else {
            pollTimer?.invalidate(); pollTimer = nil
            return
        }
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollBrowsers() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopEnforcing() {
        endTimer?.invalidate()
        endTimer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        stopObserversAndPolling()
    }

    private func stopObserversAndPolling() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        if let preferencesObserver { NotificationCenter.default.removeObserver(preferencesObserver) }
        preferencesObserver = nil
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// Hides (already running) or quits (just launched or activated) a blocked app. Never force-quits.
    private func enforce(_ app: NSRunningApplication, terminate: Bool) {
        guard isActive, app.activationPolicy == .regular, let id = app.bundleIdentifier,
              BlockedAppPolicy.enforceable(FocusSettings.blockedApps, ownBundleIdentifier: ownBundleID).contains(id) else { return }
        let name = app.localizedName ?? id
        if terminate { app.terminate() } else { app.hide() }
        HUD.show("\(name) is blocked during Focus", symbol: "moon.fill", duration: 3)
    }

    // MARK: Websites

    /// Seconds without keyboard or mouse input after which polling pauses: an idle user isn't opening new pages.
    private static let idleThreshold: TimeInterval = 30

    /// Checks the frontmost browser's tab. Background browsers aren't polled (each check runs `osascript`); they're
    /// checked when they come to the front. Polling also pauses while the user is idle.
    private func pollBrowsers(force: Bool = false) {
        guard isActive, !pollInFlight else { return }
        let sites = FocusSettings.blockedSites
        guard !sites.isEmpty, let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return }
        let browsers = Preferences.enabledBrowsers.filter {
            $0.bundleIdentifier == front && BrowserTabScript.supportsTabs($0) && !deniedBrowsers.contains($0.id)
        }
        guard !browsers.isEmpty else { return }
        if !force {
            let anyInput = CGEventType(rawValue: ~0)!
            guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < Self.idleThreshold else { return }
        }
        pollInFlight = true
        Task {
            defer { pollInFlight = false }
            for browser in browsers where isActive {
                await check(browser, sites: sites)
            }
        }
    }

    private func check(_ browser: BrowserDefinition, sites: [String]) async {
        guard Preferences.browserEnabled(browser.id) else { return }
        guard let script = BrowserTabScript.activeTabScript(for: browser) else { return }
        switch await AppleScriptRunner.run(script, timeout: 3) {
        case .failure(let message):
            if message.contains("-1743") { automationDenied(browser) }
        case .success(let output):
            guard isActive, Preferences.browserEnabled(browser.id), let tab = BrowserTabScript.parseActiveTab(output),
                  let domain = DomainMatcher.blockedDomain(for: tab.url, in: sites) else { return }
            // The close script re-reads the tab and only closes it if its URL is unchanged since we looked.
            guard let close = Self.closeIfUnchangedScript(browser: browser, url: tab.url),
                  case .success(let result) = await AppleScriptRunner.run(close, timeout: 3),
                  result.trimmingCharacters(in: .whitespacesAndNewlines) == "closed" else { return }
            recentlyBlocked.insert(BlockedPage(url: tab.url, domain: domain, date: .now), at: 0)
            recentlyBlocked = Array(recentlyBlocked.prefix(10))
            HUD.show("\(domain) is blocked during Focus", symbol: "moon.fill", duration: 3)
            post(title: "Blocked during Focus", body: "\(domain) was closed in \(browser.name).")
        }
    }

    private static func closeIfUnchangedScript(browser: BrowserDefinition, url: String) -> String? {
        guard BrowserTabScript.supportsTabs(browser) else { return nil }
        let tab = browser.engine == .safari ? "current tab of front window" : "active tab of front window"
        let escaped = url.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application id "\(browser.bundleIdentifier)"
            if (count of windows) is 0 then return "none"
            set t to \(tab)
            if (URL of t) is "\(escaped)" then
                close t
                return "closed"
            end if
            return "changed"
        end tell
        """
    }

    private func automationDenied(_ browser: BrowserDefinition) {
        guard !deniedBrowsers.contains(browser.id) else { return }
        deniedBrowsers.append(browser.id)
        HUD.show("Allow Automation for \(browser.name) to block sites", symbol: "exclamationmark.triangle.fill", duration: 4)
        post(title: "Focus can't block sites in \(browser.name)",
             body: "Allow Nemo to control \(browser.name) in System Settings › Privacy & Security › Automation.")
    }

    private func post(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: Self.notificationPrefix + "event." + UUID().uuidString, content: content, trigger: nil)
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    func deniedBrowserNames() -> [String] {
        deniedBrowsers.compactMap { BrowserTabsService.definition($0)?.name }
    }

    // MARK: StatusContributor

    func contribute(to inputs: inout StatusInputs, now: Date) {
        guard let session = tracker.session, !session.isExpired(at: now) else { return }
        inputs.focusRemaining = session.remaining(at: now)
    }

    func menuItems(now: Date) -> [NSMenuItem] {
        guard let session = tracker.session, !session.isExpired(at: now) else { return [] }
        var items = [NSMenuItem.sectionHeader("Focus · \(DurationFormatter.clock(session.remaining(at: now))) left")]
        items.append(ClosureMenuItem(title: "End Focus", symbol: "moon.zzz.fill") { [weak self] in self?.endSession() })
        for name in deniedBrowserNames() {
            items.append(ClosureMenuItem(title: "Allow Automation for \(name)…", symbol: "exclamationmark.triangle") {
                if let url = URL(string: BrowserTabsService.automationSettingsURL) { NSWorkspace.shared.open(url) }
            })
        }
        return items
    }
}
