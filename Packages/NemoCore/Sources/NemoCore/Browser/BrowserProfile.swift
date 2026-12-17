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

/// The saved value is a Chromium directory or a Safari profile name.
public struct LinkProfileOption: Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String

    public init(id: String, displayName: String? = nil) {
        self.id = id
        self.displayName = displayName ?? id
    }
}

enum ChromiumLocalState {
    /// Profiles from `Local State` (`profile.info_cache`), with `Default` first.
    static func profiles(in data: Data) -> [LinkProfileOption] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: Any] else {
            return []
        }
        return cache.map { id, info in
            let name = ((info as? [String: Any])?["name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            return LinkProfileOption(id: id, displayName: name.isEmpty ? id : name)
        }.sorted { lhs, rhs in
            if lhs.id == "Default" { return rhs.id != "Default" }
            if rhs.id == "Default" { return false }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    static func profiles(at file: URL) -> [LinkProfileOption] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return profiles(in: data)
    }
}

/// Only Settings needs profile labels. Keep all file access off the main actor and out of link handling.
public actor LinkProfileCache {
    public static let shared = LinkProfileCache()

    private struct Stamp: Equatable {
        let modified: Date
        let size: UInt64
        let inode: UInt64

        init?(_ file: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let modified = attributes[.modificationDate] as? Date,
                  let size = attributes[.size] as? UInt64,
                  let inode = attributes[.systemFileNumber] as? UInt64 else { return nil }
            self.modified = modified
            self.size = size
            self.inode = inode
        }
    }

    private var entries: [String: (stamp: Stamp, profiles: [LinkProfileOption])] = [:]
    private let home: URL
    private let read: @Sendable (URL) -> [LinkProfileOption]

    init(home: URL = .homeDirectory, read: @escaping @Sendable (URL) -> [LinkProfileOption] = ChromiumLocalState.profiles(at:)) {
        self.home = home
        self.read = read
    }

    public func profiles() -> [String: [LinkProfileOption]] {
        for browser in LinkRoutingBrowser.supported {
            guard let path = browser.dataPath else { continue }
            let file = home.appending(path: path).appending(path: "Local State")
            guard let stamp = Stamp(file) else {
                entries[browser.bundleID] = nil
                continue
            }
            if entries[browser.bundleID]?.stamp == stamp { continue }
            let profiles = read(file)
            // A partial write or a temporary read failure should be retried on the next refresh.
            entries[browser.bundleID] = profiles.isEmpty ? nil : (stamp, profiles)
        }
        return entries.mapValues(\.profiles)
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
        var profiles = ChromiumLocalState.profiles(at: root.appending(path: "Local State"))
        if profiles.first?.id != "Default" {
            profiles.insert(LinkProfileOption(id: "Default"), at: 0)
        }
        return profiles.compactMap { info in
            let dir = root.appending(path: info.id)
            return profile(browser, id: info.id, name: info.displayName, history: dir.appending(path: "History"),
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
