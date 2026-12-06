import AppKit
import OSLog
import NemoCore

/// Bookmarks and history from installed browsers, reloaded in the background when their files change.
@MainActor
final class BrowserDataStore {
    static let shared = BrowserDataStore()

    private(set) var links: [BrowserLink] = []
    private var cachedItems: [SearchItem] = []
    private var itemsBuiltAt = Date.distantPast
    private(set) var isLoaded = false
    private var linksByKey: [String: BrowserLink] = [:]
    /// Site icons the browsers cached, by host without `www.`.
    private var faviconData: [String: Data] = [:]
    private var favicons: [String: NSImage] = [:]
    private var cache = BrowserDataCache()
    private var lastCheck = Date.distantPast
    private var loading: Task<Void, Never>?
    var isLoading: Bool { loading != nil }
    private var accessRevision = 0
    private var observers: [@MainActor () -> Void] = []
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Browser")

    /// Installed browsers whose data macOS hides until Nemo has Full Disk Access.
    private(set) var blockedBrowsers: [BrowserDefinition] = []
    static let fullDiskAccessURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    /// Called after bookmarks or history change.
    func onChange(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    /// Search items for every link; rebuilt when their "5m ago" accessories go stale.
    var items: [SearchItem] {
        if Date.now.timeIntervalSince(itemsBuiltAt) > 60 {
            let now = Date.now
            cachedItems = links.map { $0.searchItem(now: now) }
            itemsBuiltAt = now
        }
        return cachedItems
    }

    var bookmarkItems: [SearchItem] { items.filter { $0.subtype == .bookmark } }

    var blockedBrowserNames: String {
        ListFormatter.localizedString(byJoining: blockedBrowsers.map(\.name))
    }

    func link(for item: SearchItem) -> BrowserLink? {
        guard item.source == .browser, item.stableKey.hasPrefix("browser:") else { return nil }
        return linksByKey[item.stableKey]
    }

    /// Reloads if more than `interval` has passed and a browser's files changed.
    func refreshIfNeeded(interval: TimeInterval = 30) {
        guard !Preferences.enabledBrowsers.isEmpty else { return }
        guard loading == nil, Date.now.timeIntervalSince(lastCheck) >= interval else { return }
        lastCheck = .now
        let revision = accessRevision
        loading = Task { [weak self] in
            await self?.reload()
            if self?.accessRevision == revision { self?.loading = nil }
        }
    }

    /// Waits for the first load (or a load in progress).
    func ensureLoaded() async {
        if !isLoaded, loading == nil { refreshIfNeeded(interval: 0) }
        await loading?.value
    }

    func accessChanged() {
        let wasLoaded = isLoaded || loading != nil
        accessRevision += 1
        loading?.cancel()
        loading = nil
        cache.reset()
        links = []
        linksByKey = [:]
        cachedItems = []
        faviconData = [:]
        favicons = [:]
        blockedBrowsers = []
        isLoaded = false
        itemsBuiltAt = .distantPast
        IconCache.shared.invalidateBrowserIcons()
        observers.forEach { $0() }
        if Preferences.bookmarksInRoot || wasLoaded { refreshIfNeeded(interval: 0) }
    }

    private func reload() async {
        let revision = accessRevision
        let browsers = Preferences.enabledBrowsers
        let blocked = await Task.detached(priority: .utility) { Self.blockedBrowsers(browsers) }.value
        guard !Task.isCancelled, revision == accessRevision else { return }
        if blocked != blockedBrowsers {
            blockedBrowsers = blocked
            cache.reset()
        }
        // Only profiles whose files changed are re-read; history changes constantly while browsing.
        let (cache, result) = await Task.detached(priority: .utility) { [cache] in
            var cache = cache
            let result = cache.update(BrowserProfiles.discover(browsers: browsers))
            return (cache, result)
        }.value
        guard !Task.isCancelled, revision == accessRevision else { return }
        self.cache = cache
        isLoaded = true
        guard let result else { return }
        for error in result.errors where !blocked.contains(where: { error.hasPrefix("\($0.id):") }) {
            logger.error("Reading browser data failed: \(error, privacy: .public)")
        }
        links = result.links
        linksByKey = Dictionary(result.links.map { ($0.stableKey, $0) }, uniquingKeysWith: { first, _ in first })
        faviconData = result.favicons
        favicons = [:]
        itemsBuiltAt = .distantPast
        IconCache.shared.invalidateBrowserIcons()
        logger.info("Loaded \(result.links.count) browser links (\(self.bookmarkItems.count) bookmarks, \(result.favicons.count) favicons; re-read \(result.reloaded.count) profiles)")
        observers.forEach { $0() }
    }

    /// Browsers whose data folder exists but can't be listed (macOS privacy protection).
    private nonisolated static func blockedBrowsers(_ browsers: [BrowserDefinition]) -> [BrowserDefinition] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return browsers.filter { browser in
            let path = home.appending(path: browser.dataPath).path(percentEncoded: false)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
            if browser.engine == .safari {
                return !FileManager.default.isReadableFile(atPath: path + "/Bookmarks.plist")
            }
            return (try? FileManager.default.contentsOfDirectory(atPath: path)) == nil
        }
    }

    // MARK: Opening

    /// The installed browser that knows `item`'s page, preferring the first one it was found in.
    func browser(for item: SearchItem) -> (definition: BrowserDefinition, app: URL)? {
        let ids: [String]
        if let tabBrowser = BrowserTab.browserID(fromKey: item.stableKey) {
            ids = [tabBrowser]
        } else if let link = link(for: item) {
            ids = link.browserIDs
        } else {
            return nil
        }
        for id in ids {
            if Preferences.browserEnabled(id), let definition = BrowserDefinition.all.first(where: { $0.id == id }),
               let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: definition.bundleIdentifier) {
                return (definition, app)
            }
        }
        return nil
    }

    /// Opens `item` in the browser it came from; `false` when it isn't a browser item.
    func open(_ item: SearchItem) -> Bool {
        if BrowserTabsService.shared.focus(item) { return true }
        guard case .url(let string) = item.target, let url = URL(string: string), let browser = browser(for: item) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: browser.app, configuration: configuration) { [logger] _, error in
            if let error {
                logger.error("Opening in \(browser.definition.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return true
    }

    func icon(for item: SearchItem) -> NSImage? {
        if case .url(let url) = item.target, let host = BrowserFavicons.host(of: url), let favicon = favicon(host: host) {
            return favicon
        }
        guard let app = browser(for: item)?.app else { return nil }
        return NSWorkspace.shared.icon(forFile: app.path(percentEncoded: false))
    }

    private func favicon(host: String) -> NSImage? {
        if let image = favicons[host] { return image }
        guard let data = faviconData[host], let image = NSImage(data: data), image.isValid else { return nil }
        favicons[host] = image
        return image
    }
}
