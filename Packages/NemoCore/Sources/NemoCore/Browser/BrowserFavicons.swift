import Foundation

/// Reads site icons that browsers already cached locally, keyed by host (without `www.`).
public enum BrowserFavicons {
    /// Bitmaps larger than this are only used when nothing smaller exists.
    static let preferredMaxWidth = 64

    public static func read(for profile: BrowserProfile) throws -> [String: Data] {
        guard let historyPath = profile.historyPath else { return [:] }
        let directory = (historyPath as NSString).deletingLastPathComponent
        switch profile.browser.engine {
        case .chromium:
            let path = (directory as NSString).appendingPathComponent("Favicons")
            guard FileManager.default.fileExists(atPath: path) else { return [:] }
            return try SQLiteDatabase.withSnapshot(of: path) { try chromium($0) }
        case .firefox:
            let path = (directory as NSString).appendingPathComponent("favicons.sqlite")
            guard FileManager.default.fileExists(atPath: path) else { return [:] }
            return try SQLiteDatabase.withSnapshot(of: path) { try firefox($0) }
        case .safari:
            return [:]
        }
    }

    static func chromium(_ database: SQLiteDatabase) throws -> [String: Data] {
        let rows = try database.query("""
            SELECT m.page_url, b.width, b.image_data FROM icon_mapping m
            JOIN favicon_bitmaps b ON b.icon_id = m.icon_id
            WHERE b.image_data IS NOT NULL
            """) { row -> (String, Int, Data)? in
            guard let url = row.text(0), let data = row.blob(2) else { return nil }
            return (url, Int(row.int(1)), data)
        }
        return pickBest(rows)
    }

    static func firefox(_ database: SQLiteDatabase) throws -> [String: Data] {
        let rows = try database.query("""
            SELECT p.page_url, i.width, i.data FROM moz_icons_to_pages ip
            JOIN moz_pages_w_icons p ON p.id = ip.page_id
            JOIN moz_icons i ON i.id = ip.icon_id
            WHERE i.data IS NOT NULL
            """) { row -> (String, Int, Data)? in
            guard let url = row.text(0), let data = row.blob(2) else { return nil }
            return (url, Int(row.int(1)), data)
        }
        return pickBest(rows)
    }

    /// One icon per host: the largest bitmap up to `preferredMaxWidth`, otherwise the smallest larger one.
    static func pickBest(_ rows: [(url: String, width: Int, data: Data)]) -> [String: Data] {
        var best: [String: (width: Int, data: Data)] = [:]
        for row in rows {
            guard BrowserLinks.isWebURL(row.url), let host = host(of: row.url) else { continue }
            if let current = best[host], !isBetter(row.width, than: current.width) { continue }
            best[host] = (row.width, row.data)
        }
        return best.mapValues(\.data)
    }

    static func isBetter(_ width: Int, than current: Int) -> Bool {
        let fits = width <= preferredMaxWidth, currentFits = current <= preferredMaxWidth
        if fits != currentFits { return fits }
        return fits ? width > current : width < current
    }

    public static func host(of url: String) -> String? {
        guard let host = URL(string: url)?.host()?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
