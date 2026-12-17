import Foundation

/// How a browser stores its history and bookmarks.
public enum BrowserEngine: String, Sendable, Hashable {
    case chromium
    case firefox
    case safari
}

/// A browser Nemo knows how to read.
public struct BrowserDefinition: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let bundleIdentifier: String
    public let engine: BrowserEngine
    /// Data directory relative to the home folder.
    public let dataPath: String

    public init(id: String, name: String, bundleIdentifier: String, engine: BrowserEngine, dataPath: String) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.engine = engine
        self.dataPath = dataPath
    }

    public static let all: [BrowserDefinition] = [
        BrowserDefinition(id: "safari", name: "Safari", bundleIdentifier: "com.apple.Safari", engine: .safari, dataPath: "Library/Safari"),
        BrowserDefinition(id: "chrome", name: "Google Chrome", bundleIdentifier: "com.google.Chrome", engine: .chromium, dataPath: "Library/Application Support/Google/Chrome"),
        BrowserDefinition(id: "arc", name: "Arc", bundleIdentifier: "company.thebrowser.Browser", engine: .chromium, dataPath: "Library/Application Support/Arc/User Data"),
        BrowserDefinition(id: "brave", name: "Brave", bundleIdentifier: "com.brave.Browser", engine: .chromium, dataPath: "Library/Application Support/BraveSoftware/Brave-Browser"),
        BrowserDefinition(id: "edge", name: "Microsoft Edge", bundleIdentifier: "com.microsoft.edgemac", engine: .chromium, dataPath: "Library/Application Support/Microsoft Edge"),
        BrowserDefinition(id: "vivaldi", name: "Vivaldi", bundleIdentifier: "com.vivaldi.Vivaldi", engine: .chromium, dataPath: "Library/Application Support/Vivaldi"),
        BrowserDefinition(id: "helium", name: "Helium", bundleIdentifier: "net.imput.helium", engine: .chromium, dataPath: "Library/Application Support/net.imput.helium"),
        BrowserDefinition(id: "chromium", name: "Chromium", bundleIdentifier: "org.chromium.Chromium", engine: .chromium, dataPath: "Library/Application Support/Chromium"),
        BrowserDefinition(id: "firefox", name: "Firefox", bundleIdentifier: "org.mozilla.firefox", engine: .firefox, dataPath: "Library/Application Support/Firefox/Profiles"),
    ]
}

/// One browser profile's data files.
public struct BrowserProfile: Sendable, Hashable, Identifiable {
    public let browser: BrowserDefinition
    /// Directory name (`Default`, `Profile 1`, `abcd.default-release`).
    public let profileID: String
    public let profileName: String
    public let historyPath: String?
    public let bookmarksPath: String?

    public var id: String { "\(browser.id):\(profileID)" }

    public init(browser: BrowserDefinition, profileID: String, profileName: String, historyPath: String?, bookmarksPath: String?) {
        self.browser = browser
        self.profileID = profileID
        self.profileName = profileName
        self.historyPath = historyPath
        self.bookmarksPath = bookmarksPath
    }
}

/// A Chromium-family profile listed in the browser's `Local State` file.
public struct ChromiumProfileInfo: Sendable, Hashable, Identifiable {
    /// Directory name (`Default`, `Profile 1`), which is what Chromium's `--profile-directory` flag takes.
    public let directory: String
    /// Name shown in the browser, or the directory name when the profile has none.
    public let displayName: String

    public var id: String { directory }

    public init(directory: String, displayName: String) {
        self.directory = directory
        self.displayName = displayName
    }
}

public enum ChromiumLocalState {
    /// Profiles from `Local State` (`profile.info_cache`), with `Default` first.
    public static func profiles(in data: Data) -> [ChromiumProfileInfo] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: Any] else {
            return []
        }
        var names: [String: String] = [:]
        for (id, info) in cache {
            let name = ((info as? [String: Any])?["name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            names[id] = name.isEmpty ? id : name
        }
        return sortedDirectories(names.keys).map {
            ChromiumProfileInfo(directory: $0, displayName: names[$0] ?? $0)
        }
    }

    /// Profiles in the browser data folder at `root`, which contains `Local State`.
    public static func profiles(root: URL) -> [ChromiumProfileInfo] {
        guard let data = try? Data(contentsOf: root.appending(path: "Local State")) else { return [] }
        return profiles(in: data)
    }

    /// Profiles for a Chromium-family browser under `home`. Other engines return an empty list.
    public static func profiles(for browser: BrowserDefinition, home: URL = URL.homeDirectory) -> [ChromiumProfileInfo] {
        guard browser.engine == .chromium else { return [] }
        return profiles(root: home.appending(path: browser.dataPath))
    }

    static func sortedDirectories<S: Sequence>(_ ids: S) -> [String] where S.Element == String {
        ids.sorted { lhs, rhs in
            if lhs == "Default" { return rhs != "Default" }
            if rhs == "Default" { return false }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }
}

public enum BrowserProfiles {
    /// Profiles with history or bookmarks under `home`.
    public static func discover(
        home: URL = URL.homeDirectory,
        browsers: [BrowserDefinition] = BrowserDefinition.all,
        fileManager: FileManager = .default
    ) -> [BrowserProfile] {
        browsers.flatMap { browser -> [BrowserProfile] in
            let root = home.appending(path: browser.dataPath)
            switch browser.engine {
            case .safari:
                return profile(browser, id: "Default", name: "Default", history: root.appending(path: "History.db"),
                               bookmarks: root.appending(path: "Bookmarks.plist"), fileManager: fileManager).map { [$0] } ?? []
            case .chromium:
                return chromiumProfiles(browser, root: root, fileManager: fileManager)
            case .firefox:
                let dirs = (try? fileManager.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
                return dirs.sorted().compactMap { dir in
                    let places = root.appending(path: dir).appending(path: "places.sqlite")
                    let name = dir.split(separator: ".", maxSplits: 1).last.map(String.init) ?? dir
                    return profile(browser, id: dir, name: name, history: places, bookmarks: places, fileManager: fileManager)
                }
            }
        }
    }

    private static func chromiumProfiles(_ browser: BrowserDefinition, root: URL, fileManager: FileManager) -> [BrowserProfile] {
        let names = Dictionary(ChromiumLocalState.profiles(root: root).map { ($0.directory, $0.displayName) },
                               uniquingKeysWith: { first, _ in first })
        var ids = Set(names.keys)
        ids.insert("Default")
        return ChromiumLocalState.sortedDirectories(ids).compactMap { id in
            let dir = root.appending(path: id)
            return profile(browser, id: id, name: names[id] ?? id, history: dir.appending(path: "History"),
                           bookmarks: dir.appending(path: "Bookmarks"), fileManager: fileManager)
        }
    }

    private static func profile(_ browser: BrowserDefinition, id: String, name: String, history: URL, bookmarks: URL, fileManager: FileManager) -> BrowserProfile? {
        let historyPath = history.path(percentEncoded: false)
        let bookmarksPath = bookmarks.path(percentEncoded: false)
        let hasHistory = fileManager.fileExists(atPath: historyPath)
        let hasBookmarks = fileManager.fileExists(atPath: bookmarksPath)
        guard hasHistory || hasBookmarks else { return nil }
        return BrowserProfile(browser: browser, profileID: id, profileName: name,
                              historyPath: hasHistory ? historyPath : nil, bookmarksPath: hasBookmarks ? bookmarksPath : nil)
    }
}
