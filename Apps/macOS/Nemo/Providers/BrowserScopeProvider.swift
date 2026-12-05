import AppKit
import SwiftUI
import NemoCore

/// Browser scope: bookmarks and recent history from every installed browser, merged by URL.
@MainActor
final class BrowserScopeProvider: ScopeProvider {
    let scope = SearchScope.browser

    private static let accessKey = "browser.fullDiskAccess"

    func search(_ query: String) async -> [ResultSection] {
        let store = BrowserDataStore.shared
        let tabsService = BrowserTabsService.shared
        guard !Preferences.enabledBrowsers.isEmpty else {
            return [ResultSection("Browser", items: [SearchItem(
                stableKey: "browser.enable",
                title: "Choose browsers to access",
                subtitle: "Browser access is off. Enable individual browsers in Nemo Settings.",
                subtype: .systemCommand,
                target: .url("\(AppIdentity.urlScheme)://settings/web"),
                symbolName: "lock.shield"
            )])]
        }
        store.refreshIfNeeded()
        async let tabsRefreshed: Void = tabsService.refresh()
        await store.ensureLoaded()
        await tabsRefreshed
        guard !Task.isCancelled else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let tabs = tabsService.items()
        // Pages already open as tabs only show up as tabs.
        let openKeys = Set(tabsService.tabs.map { "browser:" + BrowserLinks.key(for: $0.url) })
        let items = store.items.filter { $0.subtype == .bookmark || !openKeys.contains($0.stableKey) }
        var permissions: [SearchItem] = []
        if !store.blockedBrowsers.isEmpty { permissions.append(Self.accessItem(store.blockedBrowserNames)) }
        if !tabsService.deniedBrowsers.isEmpty {
            permissions.append(Self.automationItem(ListFormatter.localizedString(byJoining: tabsService.deniedBrowsers.map(\.name))))
        }
        let accessRow = permissions.isEmpty ? [] : [ResultSection("Permissions", items: permissions)]

        guard !trimmed.isEmpty else {
            let links = Dictionary(store.links.compactMap { link in link.lastVisit.map { (link.stableKey, $0) } }, uniquingKeysWith: { first, _ in first })
            let recent = items.filter { links[$0.stableKey] != nil }
            let recentItems = recent.sorted { (links[$0.stableKey] ?? .distantPast) > (links[$1.stableKey] ?? .distantPast) }.prefix(10)
            let bookmarks = items.filter { $0.subtype == .bookmark }
                .sorted { $0.sourceQualityBoost != $1.sourceQualityBoost ? $0.sourceQualityBoost > $1.sourceQualityBoost : $0.title < $1.title }
                .prefix(30)
            let sections = [
                ResultSection("Open Tabs", items: Array(tabs.prefix(50))),
                ResultSection("Recently Visited", items: Array(recentItems)),
                ResultSection("Bookmarks", items: Array(bookmarks)),
            ].filter { !$0.results.isEmpty }
            if sections.isEmpty && accessRow.isEmpty {
                return [ResultSection("Browser", items: [Self.emptyItem])]
            }
            return sections + accessRow
        }

        let results = await Task.detached(priority: .userInitiated) {
            SearchEngine.search(trimmed, in: tabs + items, limit: 60)
        }.value
        guard !Task.isCancelled else { return [] }
        return [ResultSection("Results", results: results)].filter { !$0.results.isEmpty } + accessRow
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        if item.stableKey == Self.accessKey || item.stableKey == Self.automationKey { return "Open Privacy Settings" }
        return nil
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard BrowserTabsService.shared.tab(for: item) != nil else { return [] }
        return [LauncherAction(id: "closeTab", title: "Close Tab", symbol: "xmark.square", shortcut: "⌃X") {
            Task {
                await BrowserTabsService.shared.close(item)
                context.refresh()
            }
        }]
    }

    private static let automationKey = "browser.automation"

    private static func automationItem(_ names: String) -> SearchItem { SearchItem(
        stableKey: automationKey,
        title: "Allow Automation",
        subtitle: "Needed to list open tabs in \(names)",
        subtype: .systemCommand,
        target: .url(BrowserTabsService.automationSettingsURL),
        symbolName: "lock.shield"
    ) }

    private static func accessItem(_ names: String) -> SearchItem { SearchItem(
        stableKey: accessKey,
        title: "Allow Full Disk Access",
        subtitle: "Needed to read \(names)",
        subtype: .systemCommand,
        target: .url(BrowserDataStore.fullDiskAccessURL),
        symbolName: "lock.shield"
    ) }

    private static let emptyItem = SearchItem(
        stableKey: "browser.empty",
        title: "No bookmarks or history found",
        subtitle: "Supports Safari, Chrome, Arc, Brave, Edge, Vivaldi, Helium, Chromium and Firefox.",
        subtype: .systemCommand,
        target: .command(id: "browser.empty"),
        symbolName: "bookmark.slash"
    )

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        item.stableKey == "browser.empty"
    }
}
