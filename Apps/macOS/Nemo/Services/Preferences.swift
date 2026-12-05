import Foundation
import NemoCore
import OSLog

/// UserDefaults-backed app preferences.
enum Preferences {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Preferences")

    enum Key {
        static let popToRootSeconds = "popToRootSeconds"
        static let webSearchEngine = "webSearchEngine"
        static let terminalBundleID = "terminalBundleID"
        static let editorBundleID = "editorBundleID"
        static let webSuggestions = "webSuggestions"
        static let bangUsage = "bangUsage"
        static let bookmarksInRoot = "bookmarksInRoot"
        static func browserEnabled(_ id: String) -> String { "browserEnabled.\(id)" }
        static let showMenuBarIcon = "showMenuBarIcon"
        static let fileContentSearch = "fileContentSearch"
        static let excludedFolders = "excludedFolders"
        static let webResultsProvider = "webResultsProvider"
        static let agentWebAccess = "agentWebAccess"
        static let searxngEndpoint = "searxngEndpoint"
        static let googleSearchEngineID = "googleSearchEngineID"
        static let safariLinkRouting = "safariLinkRouting"

        static let clipboardHistory = "clipboardHistory"
        static let notesEnabled = "notesEnabled"
        static let screenshotIndexEnabled = "screenshotIndexEnabled"
        static let screenshotFolder = "screenshotFolder"
        static let screenshotIndexAll = "screenshotIndexAll"
        static let dictionaryEnabled = "dictionaryEnabled"
        static let clipboardMaxEntries = "clipboardMaxEntries"
        static let clipboardRetentionDays = "clipboardRetentionDays"
        static let clipboardExcludedApps = "clipboardExcludedApps"
        static let scriptFolders = "scriptFolders"
        static let appearance = "appearance"
        static let rememberLauncherPosition = "rememberLauncherPosition"
        static let shellTimeoutSeconds = "shellTimeoutSeconds"
        static let shellHistoryLimit = "shellHistoryLimit"
        static let shellHistory = "shellHistory"
        static let favorites = "favorites"
        static let itemHotkeys = "itemHotkeys"
        static let focusShortcutName = "focusShortcutName"
        static func scopeKeyword(_ scopeID: String) -> String { "scopeKeyword.\(scopeID)" }
    }

    static let defaultPopToRootSeconds = 90

    /// Launcher appearance: follows the system unless the user pins Light or Dark.
    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    static var appearance: Appearance {
        UserDefaults.standard.string(forKey: Key.appearance).flatMap(Appearance.init) ?? .system
    }

    static func register() {
        UserDefaults.standard.register(defaults: [
            Key.popToRootSeconds: defaultPopToRootSeconds,
            Key.webSearchEngine: WebSearchEngine.google.id,
            Key.terminalBundleID: "com.apple.Terminal",
            Key.webSuggestions: true,
            Key.bookmarksInRoot: true,
            Key.showMenuBarIcon: true,
            Key.fileContentSearch: true,
            Key.excludedFolders: FileSearch.defaultExcludedFolders.joined(separator: "\n"),
            Key.clipboardHistory: true,
            Key.notesEnabled: true,
            Key.screenshotIndexEnabled: false,
            Key.screenshotIndexAll: false,
            Key.dictionaryEnabled: true,
            Key.clipboardMaxEntries: 1000,
            Key.clipboardRetentionDays: 90,
            Key.clipboardExcludedApps: ClipboardRules.defaultExcludedApps.joined(separator: "\n"),
            Key.rememberLauncherPosition: true,
            Key.shellTimeoutSeconds: 30,
            Key.shellHistoryLimit: 50,
            Key.focusShortcutName: defaultFocusShortcutName,
        ])
    }

    /// Seconds after hiding before the launcher clears its query; negative means never.
    static var popToRootSeconds: Int {
        UserDefaults.standard.integer(forKey: Key.popToRootSeconds)
    }

    static var webSearchEngine: WebSearchEngine {
        WebSearchEngine.named(UserDefaults.standard.string(forKey: Key.webSearchEngine) ?? "")
    }

    /// Whether the web scope fetches live suggestions as you type.
    static var webSuggestions: Bool {
        UserDefaults.standard.bool(forKey: Key.webSuggestions)
    }

    /// Whether browser bookmarks appear in the root search.
    static var bookmarksInRoot: Bool {
        UserDefaults.standard.bool(forKey: Key.bookmarksInRoot)
    }

    static func browserEnabled(_ id: String) -> Bool {
        UserDefaults.standard.bool(forKey: Key.browserEnabled(id))
    }

    static var enabledBrowsers: [BrowserDefinition] {
        BrowserDefinition.all.filter { browserEnabled($0.id) }
    }

    /// Whether the Files scope also lists documents whose text matches.
    static var fileContentSearch: Bool {
        UserDefaults.standard.bool(forKey: Key.fileContentSearch)
    }

    /// Folders hidden from file results, one per line, `~` allowed.
    static var excludedFolders: [String] {
        let text = UserDefaults.standard.string(forKey: Key.excludedFolders) ?? ""
        return FileSearch.normalizeExclusions(text.components(separatedBy: .newlines), home: NSHomeDirectory())
    }

    /// The API that fills the web scope's Results section; `nil` (the default) means off.
    static var webResultsProvider: WebResultsProvider? {
        WebResultsProvider(rawValue: UserDefaults.standard.string(forKey: Key.webResultsProvider) ?? "")
    }

    static var agentWebAccess: Bool {
        UserDefaults.standard.bool(forKey: Key.agentWebAccess)
    }

    /// Settings for `provider`; the API key comes from the Keychain.
    static func webResultsConfiguration(for provider: WebResultsProvider) -> WebResultsConfiguration {
        WebResultsConfiguration(
            apiKey: Keychain().string(for: provider.keychainAccount) ?? "",
            endpoint: UserDefaults.standard.string(forKey: Key.searxngEndpoint) ?? "",
            engineID: UserDefaults.standard.string(forKey: Key.googleSearchEngineID) ?? ""
        )
    }

    static var safariLinkRouting: SafariLinkRoutingConfiguration {
        get {
            guard let data = UserDefaults.standard.data(forKey: Key.safariLinkRouting) else {
                return SafariLinkRoutingConfiguration()
            }
            do {
                return try JSONDecoder().decode(SafariLinkRoutingConfiguration.self, from: data)
            } catch {
                logger.error("Could not decode Safari link-routing settings: \(error.localizedDescription, privacy: .public)")
                return SafariLinkRoutingConfiguration()
            }
        }
        set {
            do {
                UserDefaults.standard.set(try JSONEncoder().encode(newValue), forKey: Key.safariLinkRouting)
            } catch {
                logger.error("Could not save Safari link-routing settings: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Whether copies are recorded for the Clipboard History scope.
    static var clipboardHistory: Bool {
        UserDefaults.standard.bool(forKey: Key.clipboardHistory)
    }

    static var notesEnabled: Bool { UserDefaults.standard.bool(forKey: Key.notesEnabled) }
    static var dictionaryEnabled: Bool { UserDefaults.standard.bool(forKey: Key.dictionaryEnabled) }

    static func scopeEnabled(_ scope: SearchScope) -> Bool {
        switch scope.id {
        case SearchScope.notes.id: notesEnabled
        case SearchScope.dictionary.id: dictionaryEnabled
        case SearchScope.screenshots.id: UserDefaults.standard.bool(forKey: Key.screenshotIndexEnabled)
        default: true
        }
    }

    static var clipboardMaxEntries: Int {
        max(UserDefaults.standard.integer(forKey: Key.clipboardMaxEntries), 10)
    }

    /// How long unpinned clipboard items are kept; `nil` means forever.
    static var clipboardRetention: TimeInterval? {
        let days = UserDefaults.standard.integer(forKey: Key.clipboardRetentionDays)
        return days > 0 ? TimeInterval(days) * 86_400 : nil
    }

    /// Bundle IDs whose copies are never recorded.
    static var clipboardExcludedApps: [String] {
        (UserDefaults.standard.string(forKey: Key.clipboardExcludedApps) ?? "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Extra script command folders, one per line, `~` allowed.
    static var scriptFolders: [String] {
        get {
            (UserDefaults.standard.string(forKey: Key.scriptFolders) ?? "")
                .components(separatedBy: .newlines)
                .map { ($0.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath }
                .filter { !$0.isEmpty }
        }
        set { UserDefaults.standard.set(newValue.joined(separator: "\n"), forKey: Key.scriptFolders) }
    }

    static var terminalBundleID: String {
        UserDefaults.standard.string(forKey: Key.terminalBundleID) ?? "com.apple.Terminal"
    }

    /// Empty means the first installed editor.
    static var editorBundleID: String {
        UserDefaults.standard.string(forKey: Key.editorBundleID) ?? ""
    }

    static let defaultFocusShortcutName = "Nemo Toggle Focus"

    /// Restore the launcher where it was last dragged on each display.
    static var rememberLauncherPosition: Bool {
        UserDefaults.standard.bool(forKey: Key.rememberLauncherPosition)
    }

    /// Seconds before a shell command is stopped; 0 means no limit.
    static var shellTimeoutSeconds: Int {
        max(UserDefaults.standard.integer(forKey: Key.shellTimeoutSeconds), 0)
    }

    static var shellHistoryLimit: Int {
        min(max(UserDefaults.standard.integer(forKey: Key.shellHistoryLimit), 0), 500)
    }

    static var shellHistory: ShellHistory {
        get { ShellHistory(commands: UserDefaults.standard.stringArray(forKey: Key.shellHistory) ?? [], limit: shellHistoryLimit) }
        set { UserDefaults.standard.set(newValue.commands, forKey: Key.shellHistory) }
    }

    /// Stable keys of items pinned to the top of the empty launcher, in order.
    static var favorites: FavoritesList {
        get { FavoritesList(keys: UserDefaults.standard.stringArray(forKey: Key.favorites) ?? []) }
        set { UserDefaults.standard.set(newValue.keys, forKey: Key.favorites) }
    }

    /// Stable keys of items that have their own global hotkey slot.
    static var itemHotkeys: [String] {
        get { UserDefaults.standard.stringArray(forKey: Key.itemHotkeys) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Key.itemHotkeys) }
    }

    /// The Shortcuts shortcut that Toggle Do Not Disturb runs.
    static var focusShortcutName: String {
        let name = UserDefaults.standard.string(forKey: Key.focusShortcutName)?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? defaultFocusShortcutName : name
    }

    /// The keyword that enters `scope` from the root; empty disables it.
    static func keyword(for scope: SearchScope) -> String {
        UserDefaults.standard.string(forKey: Key.scopeKeyword(scope.id)) ?? scope.defaultKeyword ?? ""
    }
}
