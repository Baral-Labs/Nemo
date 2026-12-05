import Foundation

/// A page known from bookmarks and/or history, merged across browsers by URL.
public struct BrowserLink: Sendable, Hashable, Identifiable {
    public var url: String
    public var title: String
    /// Folder path of the first bookmark for this URL.
    public var folders: [String]
    public var isBookmark: Bool
    public var visitCount: Int
    public var lastVisit: Date?
    /// Browsers that know this page, in the order first seen.
    public var browserIDs: [String]

    public var id: String { BrowserLinks.key(for: url) }
    public var stableKey: String { "browser:\(id)" }

    public init(url: String, title: String, folders: [String] = [], isBookmark: Bool, visitCount: Int = 0, lastVisit: Date? = nil, browserIDs: [String]) {
        self.url = url
        self.title = title
        self.folders = folders
        self.isBookmark = isBookmark
        self.visitCount = visitCount
        self.lastVisit = lastVisit
        self.browserIDs = browserIDs
    }

    public var displayTitle: String {
        // Drop unread-count prefixes sites add to their titles: "(18) Inbox" → "Inbox".
        let trimmed = title.replacing(/^\s*\(\d+\+?\)\s+/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? BrowserLinks.displayURL(url) : trimmed
    }

    public var host: String? {
        URL(string: url)?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
    }

    public func searchItem(now: Date = Date()) -> SearchItem {
        var keywords = folders
        if let host { keywords.append(host) }
        var boost = Double(min(60, log1p(Double(visitCount)) * 12))
        if let lastVisit {
            let hours = max(0, now.timeIntervalSince(lastVisit) / 3600)
            boost += max(0, 40 - log10(1 + hours) * 15)
        }
        return SearchItem(
            stableKey: stableKey,
            title: displayTitle,
            subtitle: BrowserLinks.displayURL(url),
            subtype: isBookmark ? .bookmark : .history,
            source: .browser,
            keywords: keywords,
            target: .url(url),
            sourceQualityBoost: boost,
            accessory: isBookmark ? nil : lastVisit.map { BrowserLinks.ago($0, now: now) }
        )
    }
}

public enum BrowserLinks {
    /// Merges bookmarks and visits into one link per URL. Non-web URLs (javascript:, chrome://, …) are dropped.
    public static func merge(bookmarks: [BrowserBookmark], visits: [BrowserVisit]) -> [BrowserLink] {
        var order: [String] = []
        var links: [String: BrowserLink] = [:]
        func add(_ key: String, _ update: (inout BrowserLink) -> Void, make: () -> BrowserLink) {
            if var link = links[key] {
                update(&link)
                links[key] = link
            } else {
                order.append(key)
                links[key] = make()
            }
        }
        for bookmark in bookmarks where isWebURL(bookmark.url) {
            add(key(for: bookmark.url), { link in
                if link.title.isEmpty { link.title = bookmark.title }
                if !link.browserIDs.contains(bookmark.browserID) { link.browserIDs.append(bookmark.browserID) }
            }, make: {
                BrowserLink(url: bookmark.url, title: bookmark.title, folders: bookmark.folders, isBookmark: true, browserIDs: [bookmark.browserID])
            })
        }
        for visit in visits where isWebURL(visit.url) {
            add(key(for: visit.url), { link in
                link.visitCount += visit.visitCount
                if link.lastVisit.map({ visit.lastVisit > $0 }) ?? true { link.lastVisit = visit.lastVisit }
                if link.title.isEmpty { link.title = visit.title }
                if !link.browserIDs.contains(visit.browserID) { link.browserIDs.append(visit.browserID) }
            }, make: {
                BrowserLink(url: visit.url, title: visit.title, isBookmark: false, visitCount: visit.visitCount, lastVisit: visit.lastVisit, browserIDs: [visit.browserID])
            })
        }
        return order.compactMap { links[$0] }
    }

    public static func isWebURL(_ url: String) -> Bool {
        let lower = url.lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://")
    }

    /// Identity used to merge the same page: scheme and `www.` ignored, host lowercased, fragment and trailing slash dropped.
    public static func key(for url: String) -> String {
        guard let components = URLComponents(string: url), var host = components.host?.lowercased() else { return url }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = components.percentEncodedPath
        if path.hasSuffix("/") { path.removeLast() }
        let port = components.port.map { ":\($0)" } ?? ""
        let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
        return host + port + path + query
    }

    /// The URL without its scheme, `www.` or trailing slash, for subtitles.
    public static func displayURL(_ url: String) -> String {
        var text = url
        for prefix in ["https://", "http://"] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.lowercased().hasPrefix("www.") { text.removeFirst(4) }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// Compact age: "now", "5m", "3h", "2d", "6w", "1y".
    public static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m"
        case ..<86_400: return "\(Int(seconds / 3600))h"
        case ..<(86_400 * 7): return "\(Int(seconds / 86_400))d"
        case ..<(86_400 * 365): return "\(Int(seconds / (86_400 * 7)))w"
        default: return "\(Int(seconds / (86_400 * 365)))y"
        }
    }
}
