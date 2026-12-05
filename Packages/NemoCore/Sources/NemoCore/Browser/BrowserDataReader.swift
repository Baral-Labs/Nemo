import Foundation

/// A bookmark read from one browser profile.
public struct BrowserBookmark: Sendable, Hashable {
    public var title: String
    public var url: String
    /// Folder names from the root ("Bookmarks Bar", "Work").
    public var folders: [String]
    public var browserID: String

    public init(title: String, url: String, folders: [String] = [], browserID: String) {
        self.title = title
        self.url = url
        self.folders = folders
        self.browserID = browserID
    }
}

/// A visited page read from one browser profile's history.
public struct BrowserVisit: Sendable, Hashable {
    public var url: String
    public var title: String
    public var visitCount: Int
    public var lastVisit: Date
    public var browserID: String

    public init(url: String, title: String, visitCount: Int, lastVisit: Date, browserID: String) {
        self.url = url
        self.title = title
        self.visitCount = visitCount
        self.lastVisit = lastVisit
        self.browserID = browserID
    }
}

public enum BrowserDataReader {
    /// Most recent pages per profile.
    public static let historyLimit = 4000

    public static func bookmarks(for profile: BrowserProfile) throws -> [BrowserBookmark] {
        guard let path = profile.bookmarksPath else { return [] }
        switch profile.browser.engine {
        case .chromium:
            return try chromiumBookmarks(Data(contentsOf: URL(filePath: path)), browserID: profile.browser.id)
        case .safari:
            return try safariBookmarks(Data(contentsOf: URL(filePath: path)), browserID: profile.browser.id)
        case .firefox:
            return try SQLiteDatabase.withSnapshot(of: path) { try firefoxBookmarks($0, browserID: profile.browser.id) }
        }
    }

    public static func history(for profile: BrowserProfile, limit: Int = historyLimit) throws -> [BrowserVisit] {
        guard let path = profile.historyPath else { return [] }
        return try SQLiteDatabase.withSnapshot(of: path) { try history($0, engine: profile.browser.engine, browserID: profile.browser.id, limit: limit) }
    }

    // MARK: Bookmarks

    static func chromiumBookmarks(_ data: Data, browserID: String) throws -> [BrowserBookmark] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any] else { return [] }
        var out: [BrowserBookmark] = []
        func walk(_ node: [String: Any], folders: [String]) {
            let name = (node["name"] as? String) ?? ""
            switch node["type"] as? String {
            case "url":
                if let url = node["url"] as? String { out.append(BrowserBookmark(title: name, url: url, folders: folders, browserID: browserID)) }
            case "folder":
                let path = name.isEmpty ? folders : folders + [name]
                for child in node["children"] as? [[String: Any]] ?? [] { walk(child, folders: path) }
            default:
                break
            }
        }
        for key in ["bookmark_bar", "other", "synced"] {
            if let root = roots[key] as? [String: Any] { walk(root, folders: []) }
        }
        return out
    }

    static func safariBookmarks(_ data: Data, browserID: String) throws -> [BrowserBookmark] {
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [] }
        let renamed = ["BookmarksBar": "Favorites", "BookmarksMenu": "Bookmarks Menu", "com.apple.ReadingList": "Reading List"]
        var out: [BrowserBookmark] = []
        func walk(_ node: [String: Any], folders: [String]) {
            switch node["WebBookmarkType"] as? String {
            case "WebBookmarkTypeLeaf":
                guard let url = node["URLString"] as? String else { return }
                let title = (node["URIDictionary"] as? [String: Any])?["title"] as? String ?? ""
                out.append(BrowserBookmark(title: title, url: url, folders: folders, browserID: browserID))
            case "WebBookmarkTypeList":
                let title = (node["Title"] as? String).map { renamed[$0] ?? $0 } ?? ""
                let path = title.isEmpty ? folders : folders + [title]
                for child in node["Children"] as? [[String: Any]] ?? [] { walk(child, folders: path) }
            default:
                break
            }
        }
        for child in root["Children"] as? [[String: Any]] ?? [] { walk(child, folders: []) }
        return out
    }

    static func firefoxBookmarks(_ db: SQLiteDatabase, browserID: String) throws -> [BrowserBookmark] {
        struct Node { let parent: Int64; let type: Int64; let title: String; let guid: String; let url: String? }
        let rootNames = ["menu________": "Bookmarks Menu", "toolbar_____": "Bookmarks Toolbar",
                         "unfiled_____": "Other Bookmarks", "mobile______": "Mobile Bookmarks"]
        var nodes: [Int64: Node] = [:]
        _ = try db.query("SELECT b.id, b.parent, b.type, b.title, b.guid, p.url FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id = b.fk") { row in
            nodes[row.int(0)] = Node(parent: row.int(1), type: row.int(2), title: row.text(3) ?? "", guid: row.text(4) ?? "", url: row.text(5))
            return ()
        }
        func folders(of id: Int64) -> [String]? {
            var path: [String] = []
            var current = nodes[id]?.parent
            var depth = 0
            while let parentID = current, let parent = nodes[parentID], depth < 64 {
                if parent.guid == "tags________" { return nil }
                if parent.guid == "root________" { break }
                path.insert(rootNames[parent.guid] ?? parent.title, at: 0)
                current = parent.parent
                depth += 1
            }
            return path.filter { !$0.isEmpty }
        }
        return nodes.sorted { $0.key < $1.key }.compactMap { id, node in
            guard node.type == 1, let url = node.url, let path = folders(of: id) else { return nil }
            return BrowserBookmark(title: node.title, url: url, folders: path, browserID: browserID)
        }
    }

    // MARK: History

    static func history(_ db: SQLiteDatabase, engine: BrowserEngine, browserID: String, limit: Int) throws -> [BrowserVisit] {
        let sql: String
        let date: (Double) -> Date
        switch engine {
        case .chromium:
            sql = "SELECT url, title, visit_count, last_visit_time FROM urls WHERE hidden = 0 AND last_visit_time > 0 ORDER BY last_visit_time DESC LIMIT ?"
            date = chromiumDate
        case .firefox:
            sql = "SELECT url, title, visit_count, last_visit_date FROM moz_places WHERE hidden = 0 AND last_visit_date IS NOT NULL ORDER BY last_visit_date DESC LIMIT ?"
            date = { Date(timeIntervalSince1970: $0 / 1_000_000) }
        case .safari:
            sql = """
            SELECT i.url, (SELECT v2.title FROM history_visits v2 WHERE v2.history_item = i.id AND v2.title IS NOT NULL ORDER BY v2.visit_time DESC LIMIT 1),
                   i.visit_count, MAX(v.visit_time) AS last FROM history_items i JOIN history_visits v ON v.history_item = i.id
            GROUP BY i.id ORDER BY last DESC LIMIT ?
            """
            date = { Date(timeIntervalSinceReferenceDate: $0) }
        }
        return try db.query(sql, bind: [Int64(limit)]) { row in
            guard let url = row.text(0) else { return nil }
            return BrowserVisit(url: url, title: row.text(1) ?? "", visitCount: Int(row.int(2)), lastVisit: date(row.double(3)), browserID: browserID)
        }
    }

    /// Chromium stores microseconds since 1601-01-01.
    static func chromiumDate(_ raw: Double) -> Date {
        Date(timeIntervalSince1970: raw / 1_000_000 - 11_644_473_600)
    }
}
