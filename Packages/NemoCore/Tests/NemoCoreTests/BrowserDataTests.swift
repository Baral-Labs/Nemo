import Foundation
import Testing
@testable import NemoCore

@Suite struct BrowserDataTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nemo-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func database(at url: URL, _ sql: String) throws {
        let db = try SQLiteDatabase(path: url.path(percentEncoded: false), writable: true, create: true)
        try db.execute(sql)
    }

    @Test func chromiumBookmarksKeepFolderPaths() throws {
        let json = """
        {"roots": {
          "bookmark_bar": {"type": "folder", "name": "Bookmarks bar", "children": [
            {"type": "url", "name": "Swift Forums", "url": "https://forums.swift.org/"},
            {"type": "folder", "name": "Work", "children": [
              {"type": "url", "name": "Jira", "url": "https://acme.atlassian.net/jira"}
            ]}
          ]},
          "other": {"type": "folder", "name": "Other bookmarks", "children": [
            {"type": "url", "name": "Script", "url": "javascript:alert(1)"}
          ]},
          "synced": {"type": "folder", "name": "Mobile bookmarks", "children": []}
        }}
        """
        let bookmarks = try BrowserDataReader.chromiumBookmarks(Data(json.utf8), browserID: "chrome")
        #expect(bookmarks.map(\.title) == ["Swift Forums", "Jira", "Script"])
        #expect(bookmarks[1].folders == ["Bookmarks bar", "Work"])
        #expect(bookmarks[0].browserID == "chrome")
    }

    @Test func safariBookmarksRenameSpecialFolders() throws {
        let plist: [String: Any] = [
            "WebBookmarkType": "WebBookmarkTypeList",
            "Children": [
                ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History"],
                ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksBar", "Children": [
                    ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://apple.com/", "URIDictionary": ["title": "Apple"]],
                ]],
                ["WebBookmarkType": "WebBookmarkTypeList", "Title": "com.apple.ReadingList", "Children": [
                    ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://example.com/post", "URIDictionary": ["title": "Later"]],
                ]],
            ],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let bookmarks = try BrowserDataReader.safariBookmarks(data, browserID: "safari")
        #expect(bookmarks.map(\.title) == ["Apple", "Later"])
        #expect(bookmarks.map(\.folders) == [["Favorites"], ["Reading List"]])
    }

    @Test func chromiumHistoryFromSnapshot() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "History")
        // 13_350_000_000_000_000 µs since 1601 ≈ 2024-01-17.
        try database(at: path, """
        CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, typed_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
        INSERT INTO urls VALUES (1, 'https://old.example/', 'Old', 2, 0, 13340000000000000, 0);
        INSERT INTO urls VALUES (2, 'https://new.example/', 'New', 9, 1, 13350000000000000, 0);
        INSERT INTO urls VALUES (3, 'https://hidden.example/', 'Hidden', 1, 0, 13360000000000000, 1);
        """)
        let profile = BrowserProfile(browser: BrowserDefinition.all.first { $0.id == "chrome" }!, profileID: "Default",
                                     profileName: "Default", historyPath: path.path(percentEncoded: false), bookmarksPath: nil)
        let visits = try BrowserDataReader.history(for: profile)
        #expect(visits.map(\.title) == ["New", "Old"])
        #expect(visits[0].visitCount == 9)
        let expected = Date(timeIntervalSince1970: 13_350_000_000 - 11_644_473_600)
        #expect(abs(visits[0].lastVisit.timeIntervalSince(expected)) < 1)
    }

    @Test func firefoxHistoryAndBookmarks() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "places.sqlite")
        try database(at: path, """
        CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, hidden INTEGER, last_visit_date INTEGER);
        CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER, parent INTEGER, title TEXT, guid TEXT);
        INSERT INTO moz_places VALUES (1, 'https://mozilla.org/', 'Mozilla', 3, 0, 1700000000000000);
        INSERT INTO moz_places VALUES (2, 'https://tagged.example/', 'Tagged', 1, 0, NULL);
        INSERT INTO moz_bookmarks VALUES (1, 2, NULL, 0, '', 'root________');
        INSERT INTO moz_bookmarks VALUES (2, 2, NULL, 1, 'toolbar', 'toolbar_____');
        INSERT INTO moz_bookmarks VALUES (3, 2, NULL, 2, 'Dev', 'devfolder___');
        INSERT INTO moz_bookmarks VALUES (4, 1, 1, 3, 'Mozilla Home', 'bm1_________');
        INSERT INTO moz_bookmarks VALUES (5, 2, NULL, 1, 'tags', 'tags________');
        INSERT INTO moz_bookmarks VALUES (6, 2, NULL, 5, 'swift', 'tagswift____');
        INSERT INTO moz_bookmarks VALUES (7, 1, 2, 6, '', 'tagentry____');
        """)
        let profile = BrowserProfile(browser: BrowserDefinition.all.first { $0.id == "firefox" }!, profileID: "x.default-release",
                                     profileName: "default-release", historyPath: path.path(percentEncoded: false),
                                     bookmarksPath: path.path(percentEncoded: false))
        let bookmarks = try BrowserDataReader.bookmarks(for: profile)
        #expect(bookmarks.map(\.title) == ["Mozilla Home"])
        #expect(bookmarks[0].folders == ["Bookmarks Toolbar", "Dev"])
        let visits = try BrowserDataReader.history(for: profile)
        #expect(visits.map(\.url) == ["https://mozilla.org/"])
        #expect(visits[0].lastVisit == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func safariHistoryUsesLatestVisitTitle() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "History.db")
        try database(at: path, """
        CREATE TABLE history_items (id INTEGER PRIMARY KEY, url TEXT, visit_count INTEGER);
        CREATE TABLE history_visits (id INTEGER PRIMARY KEY, history_item INTEGER, visit_time REAL, title TEXT);
        INSERT INTO history_items VALUES (1, 'https://webkit.org/', 4);
        INSERT INTO history_visits VALUES (1, 1, 700000000, 'WebKit (old)');
        INSERT INTO history_visits VALUES (2, 1, 710000000, 'WebKit');
        """)
        let profile = BrowserProfile(browser: BrowserDefinition.all[0], profileID: "Default", profileName: "Default",
                                     historyPath: path.path(percentEncoded: false), bookmarksPath: nil)
        let visits = try BrowserDataReader.history(for: profile)
        #expect(visits.count == 1)
        #expect(visits[0].title == "WebKit")
        #expect(visits[0].lastVisit == Date(timeIntervalSinceReferenceDate: 710_000_000))
    }

    @Test func discoversChromiumProfilesFromLocalState() throws {
        let home = try tempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appending(path: "Library/Application Support/BraveSoftware/Brave-Browser")
        for profile in ["Default", "Profile 2"] {
            try FileManager.default.createDirectory(at: root.appending(path: profile), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: root.appending(path: profile).appending(path: "Bookmarks"))
        }
        try Data(#"{"profile": {"info_cache": {"Profile 2": {"name": "Work"}, "Profile 9": {"name": "Gone"}}}}"#.utf8)
            .write(to: root.appending(path: "Local State"))
        let profiles = BrowserProfiles.discover(home: home)
        #expect(profiles.map(\.id) == ["brave:Default", "brave:Profile 2"])
        #expect(profiles[1].profileName == "Work")
        #expect(profiles[1].historyPath == nil)
        #expect(BrowserProfiles.discover(home: home, browsers: []).isEmpty)
        #expect(BrowserProfiles.discover(home: home, browsers: [BrowserDefinition.all[0]]).isEmpty)
    }

    @Test func mergeDedupesAcrossBrowsersAndPrefersBookmarkTitles() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let links = BrowserLinks.merge(
            bookmarks: [
                BrowserBookmark(title: "Swift", url: "https://www.swift.org/", folders: ["Dev"], browserID: "safari"),
                BrowserBookmark(title: "JS", url: "javascript:void(0)", browserID: "chrome"),
            ],
            visits: [
                BrowserVisit(url: "https://swift.org", title: "Swift.org - Welcome", visitCount: 3, lastVisit: now.addingTimeInterval(-7200), browserID: "chrome"),
                BrowserVisit(url: "http://swift.org/#top", title: "", visitCount: 2, lastVisit: now.addingTimeInterval(-60), browserID: "chrome"),
                BrowserVisit(url: "https://news.ycombinator.com/item?id=1", title: "", visitCount: 1, lastVisit: now.addingTimeInterval(-90_000), browserID: "brave"),
            ]
        )
        #expect(links.count == 2)
        #expect(links[0].title == "Swift")
        #expect(links[0].isBookmark)
        #expect(links[0].visitCount == 5)
        #expect(links[0].browserIDs == ["safari", "chrome"])
        #expect(links[0].lastVisit == now.addingTimeInterval(-60))

        let history = links[1].searchItem(now: now)
        #expect(history.title == "news.ycombinator.com/item?id=1")
        #expect(history.subtype == .history)
        #expect(history.accessory == "1d")
        #expect(history.keywords == ["news.ycombinator.com"])

        let bookmark = links[0].searchItem(now: now)
        #expect(bookmark.subtype == .bookmark)
        #expect(bookmark.subtitle == "swift.org")
        #expect(bookmark.keywords == ["Dev", "swift.org"])
        #expect(bookmark.accessory == nil)
        #expect(bookmark.stableKey == "browser:swift.org")
    }

    @Test func displayTitleDropsUnreadCounts() {
        let link = { (title: String) in BrowserLink(url: "https://a.example/", title: title, isBookmark: true, browserIDs: []) }
        #expect(link("(18) Unit of Value").displayTitle == "Unit of Value")
        #expect(link("(99+) Inbox").displayTitle == "Inbox")
        #expect(link("(Draft) Notes").displayTitle == "(Draft) Notes")
        #expect(link("  ").displayTitle == "a.example")
    }

    @Test func compactAges() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        #expect(BrowserLinks.ago(now.addingTimeInterval(-30), now: now) == "now")
        #expect(BrowserLinks.ago(now.addingTimeInterval(-300), now: now) == "5m")
        #expect(BrowserLinks.ago(now.addingTimeInterval(-3 * 86_400), now: now) == "3d")
        #expect(BrowserLinks.ago(now.addingTimeInterval(-21 * 86_400), now: now) == "3w")
    }
}

@Suite struct BrowserDataCacheTests {
    private func profile(_ id: String) -> BrowserProfile {
        BrowserProfile(browser: BrowserDefinition.all.first { $0.id == "chrome" }!, profileID: id, profileName: id,
                       historyPath: "/tmp/\(id)/History", bookmarksPath: nil)
    }

    private func data(_ url: String, icon: String) -> BrowserProfileData {
        BrowserProfileData(
            visits: [BrowserVisit(url: url, title: url, visitCount: 1, lastVisit: .now, browserID: "chrome")],
            favicons: ["example.com": Data(icon.utf8)]
        )
    }

    @Test func rereadsOnlyChangedProfiles() {
        let a = profile("A"), b = profile("B")
        var dates = ["A": Date(timeIntervalSince1970: 1), "B": Date(timeIntervalSince1970: 1)]
        var reads: [String] = []
        var cache = BrowserDataCache()
        func update(_ profiles: [BrowserProfile]) -> BrowserDataCache.Result? {
            cache.update(profiles, fingerprint: { [dates] in ["\($0.profileID)": dates[$0.profileID]!] }) {
                reads.append($0.profileID)
                return data("https://\($0.profileID.lowercased()).example.com/", icon: $0.profileID)
            }
        }

        let first = update([a, b])
        #expect(first?.reloaded == ["chrome:A", "chrome:B"])
        #expect(first?.links.count == 2)
        #expect(first?.favicons["example.com"] == Data("A".utf8))

        #expect(update([a, b]) == nil)

        dates["B"] = Date(timeIntervalSince1970: 2)
        let second = update([a, b])
        #expect(second?.reloaded == ["chrome:B"])
        #expect(second?.links.count == 2)
        #expect(reads == ["A", "B", "B"])
    }

    @Test func removedProfileDropsItsLinks() {
        let a = profile("A"), b = profile("B")
        var cache = BrowserDataCache()
        let read: (BrowserProfile) -> BrowserProfileData = { data("https://\($0.profileID).example.com/", icon: $0.profileID) }
        _ = cache.update([a, b], fingerprint: { _ in [:] }, read: read)
        let result = cache.update([b], fingerprint: { _ in [:] }, read: read)
        #expect(result?.reloaded == [])
        #expect(result?.links.map(\.url) == ["https://B.example.com/"])
        #expect(result?.favicons["example.com"] == Data("B".utf8))
    }

    @Test func resetRereadsEverything() {
        var cache = BrowserDataCache()
        let read: (BrowserProfile) -> BrowserProfileData = { _ in BrowserProfileData() }
        _ = cache.update([profile("A")], fingerprint: { _ in [:] }, read: read)
        cache.reset()
        #expect(cache.update([profile("A")], fingerprint: { _ in [:] }, read: read)?.reloaded == ["chrome:A"])
    }
}
