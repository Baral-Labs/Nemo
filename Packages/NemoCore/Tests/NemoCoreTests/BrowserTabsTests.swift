import Foundation
import Testing
@testable import NemoCore

@Suite struct BrowserTabsTests {
    private let chrome = BrowserDefinition.all.first { $0.id == "chrome" }!
    private let safari = BrowserDefinition.all.first { $0.id == "safari" }!
    private let arc = BrowserDefinition.all.first { $0.id == "arc" }!
    private let firefox = BrowserDefinition.all.first { $0.id == "firefox" }!

    @Test func parsesScriptOutput() {
        let f = "\u{1F}", r = "\u{1E}"
        let output = [
            "101\(f)1\(f)false\(f)https://github.com/\(f)GitHub",
            "101\(f)2\(f)true\(f)https://swift.org/\(f)Swift \(f) weird",
            "102\(f)1\(f)false\(f)chrome://settings/\(f)Settings",
            "garbage",
        ].joined(separator: r) + "\n"
        let tabs = BrowserTabScript.parse(output, browserID: "chrome")
        #expect(tabs.count == 2)
        #expect(tabs[0] == BrowserTab(browserID: "chrome", windowID: "101", index: 1, isActive: false, url: "https://github.com/", title: "GitHub"))
        #expect(tabs[1].isActive)
        #expect(tabs[1].title == "Swift \(f) weird")
        #expect(BrowserTabScript.parse("", browserID: "chrome").isEmpty)
    }

    @Test func tabKeysAndSearchItems() {
        let tab = BrowserTab(browserID: "safari", windowID: "7", index: 3, isActive: true, url: "https://www.apple.com/mac/", title: "(2) Mac")
        #expect(tab.id == "tab:safari:7:3")
        #expect(BrowserTab.browserID(fromKey: tab.id) == "safari")
        #expect(BrowserTab.browserID(fromKey: "browser:apple.com") == nil)
        let item = tab.searchItem(browserName: "Safari")
        #expect(item.title == "Mac")
        #expect(item.subtitle == "apple.com/mac")
        #expect(item.subtype == .openTab)
        #expect(item.keywords.contains("apple.com"))
        #expect(item.accessory == "Safari")
    }

    @Test func scriptsPerDialect() throws {
        #expect(BrowserTabScript.listScript(for: firefox) == nil)
        #expect(!BrowserTabScript.supportsTabs(firefox))
        let chromeList = try #require(BrowserTabScript.listScript(for: chrome))
        #expect(chromeList.contains("tell application id \"com.google.Chrome\""))
        #expect(chromeList.contains("active tab index"))
        #expect(chromeList.contains("title of every tab"))
        let safariList = try #require(BrowserTabScript.listScript(for: safari))
        #expect(safariList.contains("name of every tab"))
        #expect(safariList.contains("current tab"))
        #expect(!(try #require(BrowserTabScript.listScript(for: arc))).contains("active tab index"))

        let tab = BrowserTab(browserID: "chrome", windowID: "12", index: 4, isActive: false, url: "https://a.com", title: "A")
        let focus = try #require(BrowserTabScript.focusScript(for: tab, browser: chrome))
        #expect(focus.contains("set w to window id 12"))
        #expect(focus.contains("set active tab index of w to 4"))
        #expect(try #require(BrowserTabScript.focusScript(for: tab, browser: safari)).contains("set current tab of w to tab 4 of w"))
        #expect(try #require(BrowserTabScript.focusScript(for: tab, browser: arc)).contains("tell tab 4 of w to select"))
        #expect(try #require(BrowserTabScript.closeScript(for: tab, browser: chrome)).contains("close tab 4 of window id 12"))
        #expect(BrowserTabScript.windowReference("AB\"C") == "\"AB\\\"C\"")
    }

    @Test func pageTextScriptPerDialect() throws {
        let tab = BrowserTab(browserID: "safari", windowID: "109", index: 2, isActive: true, url: "https://a.com", title: "A")
        let safariScript = try #require(BrowserTabScript.pageTextScript(for: tab, browser: safari))
        #expect(safariScript.contains("tell application id \"com.apple.Safari\""))
        #expect(safariScript.contains("do JavaScript"))
        #expect(safariScript.contains("in tab 2 of window id 109"))
        #expect(safariScript.contains("document.body.innerText"))
        #expect(safariScript.contains("slice(0, 20000)"))
        let chromeScript = try #require(BrowserTabScript.pageTextScript(for: tab, browser: chrome, maxLength: 500))
        #expect(chromeScript.contains("tell tab 2 of window id 109 to execute javascript"))
        #expect(chromeScript.contains("slice(0, 500)"))
        #expect(BrowserTabScript.pageTextScript(for: tab, browser: firefox) == nil)
    }

    @Test func chromiumFaviconsPickBestSizePerHost() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nemo-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "Favicons").path(percentEncoded: false)
        let db = try SQLiteDatabase(path: path, writable: true, create: true)
        try db.execute("""
            CREATE TABLE icon_mapping (page_url TEXT, icon_id INTEGER);
            CREATE TABLE favicon_bitmaps (icon_id INTEGER, width INTEGER, image_data BLOB);
            INSERT INTO icon_mapping VALUES ('https://www.github.com/a', 1), ('https://github.com/b', 2), ('https://big.com/', 3), ('chrome://x', 4);
            INSERT INTO favicon_bitmaps VALUES (1, 16, x'01'), (1, 32, x'02'), (2, 128, x'03'), (3, 256, x'04'), (3, 128, x'05'), (4, 16, x'06');
            """)
        let icons = try BrowserFavicons.chromium(db)
        #expect(icons["github.com"] == Data([2]))
        #expect(icons["big.com"] == Data([5]))
        #expect(icons.count == 2)
    }

    @Test func firefoxFavicons() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nemo-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try SQLiteDatabase(path: dir.appending(path: "favicons.sqlite").path(percentEncoded: false), writable: true, create: true)
        try db.execute("""
            CREATE TABLE moz_icons (id INTEGER, width INTEGER, data BLOB);
            CREATE TABLE moz_pages_w_icons (id INTEGER, page_url TEXT);
            CREATE TABLE moz_icons_to_pages (page_id INTEGER, icon_id INTEGER);
            INSERT INTO moz_icons VALUES (1, 32, x'AA'), (2, 64, x'BB');
            INSERT INTO moz_pages_w_icons VALUES (1, 'https://mozilla.org/');
            INSERT INTO moz_icons_to_pages VALUES (1, 1), (1, 2);
            """)
        #expect(try BrowserFavicons.firefox(db) == ["mozilla.org": Data([0xBB])])
    }
}
