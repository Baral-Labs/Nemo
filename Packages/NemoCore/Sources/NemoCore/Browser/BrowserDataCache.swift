import Foundation

/// Bookmarks, history and favicons parsed from one browser profile.
public struct BrowserProfileData: Sendable {
    public var bookmarks: [BrowserBookmark] = []
    public var visits: [BrowserVisit] = []
    public var favicons: [String: Data] = [:]
    public var errors: [String] = []

    public init(bookmarks: [BrowserBookmark] = [], visits: [BrowserVisit] = [], favicons: [String: Data] = [:], errors: [String] = []) {
        self.bookmarks = bookmarks
        self.visits = visits
        self.favicons = favicons
        self.errors = errors
    }

    /// Reads everything Nemo uses from `profile`; failures are collected, not thrown.
    public static func read(_ profile: BrowserProfile) -> BrowserProfileData {
        var data = BrowserProfileData()
        data.favicons = (try? BrowserFavicons.read(for: profile)) ?? [:]
        do { data.bookmarks = try BrowserDataReader.bookmarks(for: profile) } catch { data.errors.append("\(profile.id) bookmarks: \(error)") }
        do { data.visits = try BrowserDataReader.history(for: profile) } catch { data.errors.append("\(profile.id) history: \(error)") }
        return data
    }
}

/// Keeps each profile's parsed data and re-reads only profiles whose files changed.
public struct BrowserDataCache: Sendable {
    public struct Result: Sendable {
        public var links: [BrowserLink]
        public var favicons: [String: Data]
        public var errors: [String]
        /// IDs of profiles that were read this time.
        public var reloaded: [String]
    }

    private var entries: [String: (fingerprint: [String: Date], data: BrowserProfileData)] = [:]

    public init() {}

    /// Modification dates of `profile`'s data files, including SQLite write-ahead logs.
    public static func fingerprint(_ profile: BrowserProfile) -> [String: Date] {
        var out: [String: Date] = [:]
        for path in [profile.historyPath, profile.bookmarksPath].compactMap({ $0 }) {
            for file in [path, path + "-wal"] {
                if let date = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date {
                    out[file] = date
                }
            }
        }
        return out
    }

    /// Refreshes the cache for `profiles`; `nil` when nothing changed.
    ///
    /// Profiles that disappeared are dropped. Earlier profiles win when merging, matching the
    /// order links prefer. `read` and `fingerprint` are injectable for tests.
    public mutating func update(
        _ profiles: [BrowserProfile],
        fingerprint: (BrowserProfile) -> [String: Date] = Self.fingerprint,
        read: (BrowserProfile) -> BrowserProfileData = BrowserProfileData.read
    ) -> Result? {
        let ids = Set(profiles.map(\.id))
        var changed = entries.keys.contains { !ids.contains($0) }
        entries = entries.filter { ids.contains($0.key) }
        var reloaded: [String] = []
        for profile in profiles {
            let current = fingerprint(profile)
            if let entry = entries[profile.id], entry.fingerprint == current { continue }
            entries[profile.id] = (current, read(profile))
            reloaded.append(profile.id)
            changed = true
        }
        guard changed else { return nil }
        var bookmarks: [BrowserBookmark] = []
        var visits: [BrowserVisit] = []
        var favicons: [String: Data] = [:]
        var errors: [String] = []
        for profile in profiles {
            guard let data = entries[profile.id]?.data else { continue }
            bookmarks += data.bookmarks
            visits += data.visits
            favicons.merge(data.favicons) { first, _ in first }
            errors += data.errors
        }
        return Result(links: BrowserLinks.merge(bookmarks: bookmarks, visits: visits), favicons: favicons, errors: errors, reloaded: reloaded)
    }

    /// Forgets everything so the next update re-reads every profile.
    public mutating func reset() { entries = [:] }
}
