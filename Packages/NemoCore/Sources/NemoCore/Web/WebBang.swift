import Foundation

/// A `!bang` shortcut that sends a query straight to one site's search, e.g. `!yt cats`.
public struct WebBang: Sendable, Hashable, Identifiable {
    public let key: String
    public let aliases: [String]
    public let name: String
    public let host: String
    /// URL template containing `{query}` and optionally `{bang}`.
    public let template: String
    /// Where live suggestions come from; `nil` uses the default engine's source.
    public let suggestions: SuggestionSource?

    public var id: String { key }

    public init(key: String, aliases: [String] = [], name: String, host: String, template: String, suggestions: SuggestionSource? = nil) {
        self.key = key
        self.aliases = aliases
        self.name = name
        self.host = host
        self.template = template
        self.suggestions = suggestions
    }

    public func url(for query: String) -> String {
        WebSearch.fill(template.replacingOccurrences(of: "{bang}", with: key), with: query)
    }

    public var homepage: String { "https://\(host)" }

    /// Search this bang's site for `query`.
    public func searchItem(for query: String) -> SearchItem {
        SearchItem(
            stableKey: "\(WebBang.searchKeyPrefix)\(key)",
            title: "Search \(name) for “\(query)”",
            subtitle: host,
            subtype: .directSearch,
            target: .url(url(for: query)),
            symbolName: "magnifyingglass",
            accessory: "!\(key)"
        )
    }

    /// A row that puts `!key ` into the web scope's query, keeping `rest`.
    public func pickerItem(rest: String = "") -> SearchItem {
        let query = rest.isEmpty ? "!\(key) " : "!\(key) \(rest)"
        return SearchItem(
            stableKey: "web.bang.pick.\(key)",
            title: name,
            subtitle: host,
            subtype: .directSearch,
            target: .scope(id: SearchScope.web.id, query: query),
            symbolName: "magnifyingglass.circle",
            accessory: "!\(key)"
        )
    }

    /// A row for a bang whose query is still empty: opens the site itself.
    public var homepageItem: SearchItem {
        SearchItem(
            stableKey: "web.bang.home.\(key)",
            title: "Open \(name)",
            subtitle: "Type a query to search \(name)",
            subtype: .openURL,
            target: .url(homepage),
            symbolName: "safari",
            accessory: "!\(key)"
        )
    }

    public static let searchKeyPrefix = "web.bang.search."

    /// Unknown bangs are forwarded to DuckDuckGo, which knows thousands of them.
    public static func duckDuckGo(_ key: String) -> WebBang {
        WebBang(key: key, name: "!\(key) via DuckDuckGo", host: "duckduckgo.com",
                template: "https://duckduckgo.com/?q=!{bang}%20{query}", suggestions: .duckDuckGo)
    }

    /// Normalizes user input to a bang key: lowercase, no leading `!`, only `a-z 0-9 . + _ -`.
    public static func normalizeKey(_ raw: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.+_-")
        let trimmed = raw.trimmingCharacters(in: .whitespaces).lowercased().drop { $0 == "!" }
        return String(trimmed.filter { allowed.contains($0) })
    }

    public static let builtIn: [WebBang] = [
        WebBang(key: "g", aliases: ["google"], name: "Google", host: "google.com", template: "https://www.google.com/search?q={query}", suggestions: .google),
        WebBang(key: "ddg", aliases: ["d", "duckduckgo"], name: "DuckDuckGo", host: "duckduckgo.com", template: "https://duckduckgo.com/?q={query}", suggestions: .duckDuckGo),
        WebBang(key: "yt", aliases: ["youtube"], name: "YouTube", host: "youtube.com", template: "https://www.youtube.com/results?search_query={query}", suggestions: .youtube),
        WebBang(key: "gh", aliases: ["github"], name: "GitHub", host: "github.com", template: "https://github.com/search?q={query}"),
        WebBang(key: "maps", aliases: ["gm"], name: "Google Maps", host: "google.com/maps", template: "https://www.google.com/maps/search/{query}", suggestions: .google),
        WebBang(key: "img", aliases: ["image", "images", "gi"], name: "Google Images", host: "google.com", template: "https://www.google.com/search?tbm=isch&q={query}", suggestions: .google),
        WebBang(key: "wiki", aliases: ["w", "wikipedia"], name: "Wikipedia", host: "wikipedia.org", template: "https://en.wikipedia.org/w/index.php?search={query}", suggestions: .wikipedia),
        WebBang(key: "r", aliases: ["reddit"], name: "Reddit", host: "reddit.com", template: "https://www.reddit.com/search/?q={query}"),
        WebBang(key: "a", aliases: ["amazon"], name: "Amazon", host: "amazon.com", template: "https://www.amazon.com/s?k={query}"),
        WebBang(key: "so", aliases: ["stackoverflow"], name: "Stack Overflow", host: "stackoverflow.com", template: "https://stackoverflow.com/search?q={query}"),
        WebBang(key: "mdn", name: "MDN", host: "developer.mozilla.org", template: "https://developer.mozilla.org/search?q={query}"),
        WebBang(key: "npm", name: "npm", host: "npmjs.com", template: "https://www.npmjs.com/search?q={query}", suggestions: .npm),
        WebBang(key: "imdb", name: "IMDb", host: "imdb.com", template: "https://www.imdb.com/find/?q={query}"),
        WebBang(key: "x", aliases: ["twitter"], name: "X", host: "x.com", template: "https://x.com/search?q={query}"),
        WebBang(key: "li", aliases: ["linkedin"], name: "LinkedIn", host: "linkedin.com", template: "https://www.linkedin.com/search/results/all/?keywords={query}"),
        WebBang(key: "spotify", name: "Spotify", host: "open.spotify.com", template: "https://open.spotify.com/search/{query}"),
        WebBang(key: "gt", aliases: ["translate"], name: "Google Translate", host: "translate.google.com", template: "https://translate.google.com/?sl=auto&text={query}"),
        WebBang(key: "b", aliases: ["bing"], name: "Bing", host: "bing.com", template: "https://www.bing.com/search?q={query}", suggestions: .bing),
        WebBang(key: "k", aliases: ["kagi"], name: "Kagi", host: "kagi.com", template: "https://kagi.com/search?q={query}"),
        WebBang(key: "am", aliases: ["amaps", "applemaps"], name: "Apple Maps", host: "maps.apple.com", template: "https://maps.apple.com/?q={query}"),
        WebBang(key: "wt", aliases: ["wiktionary"], name: "Wiktionary", host: "wiktionary.org", template: "https://en.wiktionary.org/w/index.php?search={query}"),
        WebBang(key: "gs", aliases: ["scholar"], name: "Google Scholar", host: "scholar.google.com", template: "https://scholar.google.com/scholar?q={query}"),
        WebBang(key: "gn", aliases: ["news"], name: "Google News", host: "news.google.com", template: "https://news.google.com/search?q={query}", suggestions: .google),
        WebBang(key: "hn", name: "Hacker News", host: "news.ycombinator.com", template: "https://hn.algolia.com/?q={query}"),
        WebBang(key: "wa", aliases: ["wolfram"], name: "Wolfram|Alpha", host: "wolframalpha.com", template: "https://www.wolframalpha.com/input?i={query}"),
        WebBang(key: "pypi", name: "PyPI", host: "pypi.org", template: "https://pypi.org/search/?q={query}"),
        WebBang(key: "crates", name: "crates.io", host: "crates.io", template: "https://crates.io/search?q={query}"),
        WebBang(key: "apple", aliases: ["adev"], name: "Apple Developer", host: "developer.apple.com", template: "https://developer.apple.com/search/?q={query}"),
        WebBang(key: "ebay", name: "eBay", host: "ebay.com", template: "https://www.ebay.com/sch/i.html?_nkw={query}"),
        WebBang(key: "pplx", aliases: ["perplexity"], name: "Perplexity", host: "perplexity.ai", template: "https://www.perplexity.ai/search?q={query}"),
        WebBang(key: "gpt", aliases: ["chatgpt"], name: "ChatGPT", host: "chatgpt.com", template: "https://chatgpt.com/?q={query}"),
    ]
}

/// The state of `!bang` typing in a web query.
public enum BangParse: Sendable, Equatable {
    /// No bang token.
    case none
    /// The last token is an unfinished `!prefix`; `rest` is the query without it.
    case selecting(prefix: String, rest: String)
    /// A finished bang token resolved to `bang`; `query` is everything else.
    case active(WebBang, query: String)
}

/// Looks up and ranks bangs by key, alias, name and host.
public struct BangCatalog: Sendable {
    public let bangs: [WebBang]
    private let byKey: [String: WebBang]
    private let popularity: [String: Int]

    public init(_ bangs: [WebBang] = WebBang.builtIn) {
        self.bangs = bangs
        var byKey: [String: WebBang] = [:]
        for bang in bangs.reversed() {
            for alias in bang.aliases { byKey[alias] = bang }
        }
        for bang in bangs { byKey[bang.key] = bang }
        self.byKey = byKey
        popularity = Dictionary(uniqueKeysWithValues: bangs.enumerated().map { ($1.key, $0) })
    }

    public func bang(named raw: String) -> WebBang? {
        byKey[WebBang.normalizeKey(raw)]
    }

    /// Finds the first `!token` in `input`. A token is finished when more text or a space follows it;
    /// finished tokens that aren't in the catalog fall back to DuckDuckGo.
    public func parse(_ input: String) -> BangParse {
        let parts = input.split(whereSeparator: \.isWhitespace).map(String.init)
        let endsWithSpace = input.last?.isWhitespace ?? false
        for (index, part) in parts.enumerated() where part.hasPrefix("!") {
            let token = String(part.dropFirst()).lowercased()
            guard !token.isEmpty, WebBang.normalizeKey(token) == token else { continue }
            var rest = parts
            rest.remove(at: index)
            let query = rest.joined(separator: " ")
            if index < parts.count - 1 || endsWithSpace {
                return .active(byKey[token] ?? .duckDuckGo(token), query: query)
            }
            return .selecting(prefix: token, rest: query)
        }
        if parts.last == "!" && !endsWithSpace {
            return .selecting(prefix: "", rest: parts.dropLast().joined(separator: " "))
        }
        return .none
    }

    /// How well `bang` matches `filter`; 0 means no match.
    public static func score(_ bang: WebBang, filter rawFilter: String) -> Int {
        let filter = String(rawFilter.trimmingCharacters(in: .whitespaces).lowercased().drop { $0 == "!" })
        guard !filter.isEmpty else { return 1 }
        let keys = [bang.key] + bang.aliases
        if keys.contains(filter) { return 1000 }
        if keys.contains(where: { $0.hasPrefix(filter) }) { return 900 }
        let name = bang.name.lowercased()
        if name == filter { return 860 }
        if name.hasPrefix(filter) { return 820 }
        let host = bang.host.lowercased()
        if host.hasPrefix(filter) || host.contains(".\(filter)") { return 760 }
        let haystack = (keys + [name, host]).joined(separator: " ")
        if haystack.contains(filter) { return 620 }
        let terms = filter.split(separator: " ")
        if terms.count > 1, terms.allSatisfy({ haystack.contains($0) }) { return 580 }
        return 0
    }

    /// Bangs matching `prefix`, best match first, then by usage, then by built-in popularity.
    public func matching(_ prefix: String, usage: [String: BangUsage] = [:], now: Date = .now, limit: Int = 24) -> [WebBang] {
        let scored = bangs.compactMap { bang -> (bang: WebBang, match: Int, usage: Double)? in
            let match = Self.score(bang, filter: prefix)
            guard match > 0 else { return nil }
            return (bang, match, usage[bang.key]?.score(at: now) ?? 0)
        }
        return scored.sorted { lhs, rhs in
            if lhs.match != rhs.match { return lhs.match > rhs.match }
            if abs(lhs.usage - rhs.usage) > 0.0001 { return lhs.usage > rhs.usage }
            return (popularity[lhs.bang.key] ?? .max) < (popularity[rhs.bang.key] ?? .max)
        }
        .prefix(limit)
        .map(\.bang)
    }
}

/// Frecency for one bang: each use adds 1 and the total halves every 14 days.
public struct BangUsage: Sendable, Codable, Hashable {
    public static let halfLife: TimeInterval = 14 * 24 * 60 * 60

    public var useCount: Int
    public var lastUsedAt: Date
    public var frecency: Double

    public init(useCount: Int = 0, lastUsedAt: Date = .distantPast, frecency: Double = 0) {
        self.useCount = useCount
        self.lastUsedAt = lastUsedAt
        self.frecency = frecency
    }

    public func score(at now: Date) -> Double {
        guard useCount > 0 else { return 0 }
        let elapsed = max(0, now.timeIntervalSince(lastUsedAt))
        return frecency * pow(0.5, elapsed / Self.halfLife)
    }

    public func recordingUse(at now: Date) -> BangUsage {
        BangUsage(useCount: useCount + 1, lastUsedAt: now, frecency: score(at: now) + 1)
    }
}
