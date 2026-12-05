import AppKit
import NemoCore

/// Menu Items scope: searches the menu bar of the app that was in front and presses the chosen item.
@MainActor
final class MenuScopeProvider: ScopeProvider {
    let scope = SearchScope.menus

    private var app: NSRunningApplication?
    private var items: [String: MenuItem] = [:]
    private static let accessKey = "menus.access"
    private static let noAppKey = "menus.noapp"
    private static let displayLimit = 200

    init() { _ = MenuBarService.shared }

    func search(_ query: String) async -> [ResultSection] {
        guard PasteSimulator.canReadAccessibility else {
            return [ResultSection("Setup", items: [SearchItem(
                stableKey: Self.accessKey,
                title: "Allow Accessibility to Search Menus",
                subtitle: "Nemo reads the front app's menu bar through Accessibility",
                subtype: .systemCommand,
                target: .command(id: Self.accessKey),
                symbolName: "hand.raised"
            )])]
        }
        guard let app = MenuBarService.shared.targetApp, let bundleID = app.bundleIdentifier else {
            return [ResultSection("Menu Items", items: [SearchItem(
                stableKey: Self.noAppKey,
                title: "No app in front",
                subtitle: "Open the launcher from the app whose menus you want to search",
                subtype: .systemCommand,
                target: .command(id: Self.noAppKey),
                symbolName: "menubar.rectangle"
            )])]
        }
        self.app = app
        let all = await MenuBarService.shared.items(for: app)
        guard !Task.isCancelled else { return [] }
        let matches = MenuSearch.filter(all, query: query).prefix(Self.displayLimit)
        items = Dictionary(matches.map { ($0.stableKey(bundleID: bundleID), $0) }, uniquingKeysWith: { first, _ in first })
        let results = matches.map { item in
            SearchItem(
                stableKey: item.stableKey(bundleID: bundleID),
                title: item.title,
                subtitle: item.isEnabled ? item.pathText : "\(item.pathText) · Unavailable",
                subtype: .systemCommand,
                target: .command(id: item.stableKey(bundleID: bundleID)),
                accessory: item.shortcut
            )
        }
        return [ResultSection(app.localizedName ?? "Menu Items", items: Array(results))]
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        switch item.stableKey {
        case Self.accessKey: return "Open Accessibility Settings"
        case Self.noAppKey: return "Close"
        default: return items[item.stableKey] == nil ? nil : "Run Menu Item"
        }
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        switch item.stableKey {
        case Self.accessKey:
            PasteSimulator.requestAccess()
            context.open(AppPermission.accessibility.settingsURL.absoluteString)
            return true
        case Self.noAppKey:
            context.close()
            return true
        default:
            guard let menuItem = items[item.stableKey], let app else { return false }
            guard menuItem.isEnabled else {
                HUD.show("“\(menuItem.title)” is unavailable right now")
                return true
            }
            context.close()
            MenuBarService.shared.press(menuItem, in: app)
            return true
        }
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let menuItem = items[item.stableKey] else { return [] }
        var actions = [LauncherAction(id: "copyMenuPath", title: "Copy Menu Path", symbol: "doc.on.doc", shortcut: "⇧⌘C") {
            context.copy(menuItem.fullPath)
        }]
        if let shortcut = menuItem.shortcut {
            actions.append(LauncherAction(id: "copyMenuShortcut", title: "Copy Shortcut", symbol: "command", shortcut: "⌥⌘C") {
                context.copy(shortcut)
            })
        }
        return actions
    }
}
