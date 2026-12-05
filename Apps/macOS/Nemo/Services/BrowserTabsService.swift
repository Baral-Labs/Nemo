import AppKit
import OSLog
import NemoCore

/// Open tabs of running, scriptable browsers, read and controlled over Apple Events.
@MainActor
final class BrowserTabsService {
    static let shared = BrowserTabsService()

    private(set) var tabs: [BrowserTab] = []
    private var tabsByKey: [String: BrowserTab] = [:]
    /// Browsers that refused Nemo's Apple Events (Automation permission denied).
    private(set) var deniedBrowsers: [BrowserDefinition] = []
    private var fetchedAt = Date.distantPast
    private var loading: Task<Void, Never>?
    private var accessRevision = 0
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "BrowserTabs")

    static let automationSettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
    private static let notAuthorized = "-1743"

    func tab(for item: SearchItem) -> BrowserTab? {
        guard let tab = tabsByKey[item.stableKey], Preferences.browserEnabled(tab.browserID) else { return nil }
        return tab
    }

    func items() -> [SearchItem] {
        tabs.map { $0.searchItem(browserName: Self.definition($0.browserID)?.name) }
    }

    /// Re-reads tabs unless they were read within `maxAge`; waits for the read.
    func refresh(maxAge: TimeInterval = 2) async {
        if loading == nil, Date.now.timeIntervalSince(fetchedAt) > maxAge {
            let revision = accessRevision
            loading = Task { [weak self] in
                await self?.load()
                if self?.accessRevision == revision { self?.loading = nil }
            }
        }
        await loading?.value
    }

    /// The active tab of a running browser, preferring the one with `bundleIdentifier`. Refreshes first.
    func activeTab(preferring bundleIdentifier: String?) async -> BrowserTab? {
        if let browser = BrowserDefinition.all.first(where: { $0.bundleIdentifier == bundleIdentifier }),
           !Preferences.browserEnabled(browser.id) { return nil }
        await refresh()
        let active = tabs.filter(\.isActive)
        return active.first { Self.definition($0.browserID)?.bundleIdentifier == bundleIdentifier } ?? active.first
    }

    func accessChanged() {
        accessRevision += 1
        loading?.cancel()
        loading = nil
        tabs = []
        tabsByKey = [:]
        deniedBrowsers = []
        fetchedAt = .distantPast
    }

    private func load() async {
        let revision = accessRevision
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let browsers = Preferences.enabledBrowsers.filter { running.contains($0.bundleIdentifier) && BrowserTabScript.supportsTabs($0) }
        let results = await withTaskGroup(of: (BrowserDefinition, AppleScriptRunner.Result).self) { group in
            for browser in browsers {
                guard let script = BrowserTabScript.listScript(for: browser) else { continue }
                group.addTask { (browser, await Self.run(script, timeout: 5)) }
            }
            var out: [(BrowserDefinition, AppleScriptRunner.Result)] = []
            for await result in group { out.append(result) }
            return out
        }
        guard !Task.isCancelled, revision == accessRevision else { return }
        var tabs: [BrowserTab] = []
        var denied: [BrowserDefinition] = []
        for browser in browsers {
            guard let result = results.first(where: { $0.0 == browser })?.1 else { continue }
            switch result {
            case .success(let output):
                tabs += BrowserTabScript.parse(output, browserID: browser.id)
            case .failure(let message):
                if message.contains(Self.notAuthorized) {
                    denied.append(browser)
                } else {
                    logger.error("Reading \(browser.name, privacy: .public) tabs failed: \(message, privacy: .public)")
                }
            }
        }
        self.tabs = tabs
        tabsByKey = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        deniedBrowsers = denied
        fetchedAt = .now
    }

    /// Brings the tab for `item` to the front; `false` when `item` isn't a known tab.
    func focus(_ item: SearchItem) -> Bool {
        guard let tab = tab(for: item), let browser = Self.definition(tab.browserID),
              let script = BrowserTabScript.focusScript(for: tab, browser: browser) else { return false }
        Task {
            if case .failure(let message) = await Self.run(script, timeout: 5) {
                logger.error("Switching to tab failed: \(message, privacy: .public)")
                // The tab may have moved; open its URL instead.
                if let url = URL(string: tab.url) { NSWorkspace.shared.open(url) }
            }
        }
        return true
    }

    func close(_ item: SearchItem) async {
        guard let tab = tab(for: item), let browser = Self.definition(tab.browserID),
              let script = BrowserTabScript.closeScript(for: tab, browser: browser) else { return }
        if case .failure(let message) = await Self.run(script, timeout: 5) {
            logger.error("Closing tab failed: \(message, privacy: .public)")
        }
        fetchedAt = .distantPast
        await refresh()
    }

    nonisolated static func definition(_ id: String) -> BrowserDefinition? {
        BrowserDefinition.all.first { $0.id == id }
    }

    private nonisolated static func run(_ source: String, timeout: TimeInterval) async -> AppleScriptRunner.Result {
        await AppleScriptRunner.run(source, timeout: timeout)
    }
}
