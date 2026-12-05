import Foundation

/// A web search engine described by a URL template containing `{query}`.
public struct WebSearchEngine: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let template: String

    public init(id: String, name: String, template: String) {
        self.id = id
        self.name = name
        self.template = template
    }

    public static let google = WebSearchEngine(id: "google", name: "Google", template: "https://www.google.com/search?q={query}")
    public static let duckDuckGo = WebSearchEngine(id: "duckduckgo", name: "DuckDuckGo", template: "https://duckduckgo.com/?q={query}")
    public static let bing = WebSearchEngine(id: "bing", name: "Bing", template: "https://www.bing.com/search?q={query}")
    public static let kagi = WebSearchEngine(id: "kagi", name: "Kagi", template: "https://kagi.com/search?q={query}")
    public static let builtIn: [WebSearchEngine] = [.google, .duckDuckGo, .bing, .kagi]

    public static func named(_ id: String) -> WebSearchEngine {
        builtIn.first { $0.id == id } ?? .google
    }

    public func url(for query: String) -> String {
        WebSearch.fill(template, with: query)
    }

    public func searchItem(for query: String) -> SearchItem {
        SearchItem(
            stableKey: "web.search.\(id)",
            title: "Search \(name) for “\(query)”",
            subtype: .directSearch,
            target: .url(url(for: query)),
            symbolName: "magnifyingglass"
        )
    }
}

public enum WebSearch {
    private static let queryAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=?#/")
        return set
    }()

    /// Replaces `{query}` with the percent-encoded query.
    public static func fill(_ template: String, with query: String) -> String {
        let encoded = query.trimmingCharacters(in: .whitespaces)
            .addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? query
        return template.replacingOccurrences(of: "{query}", with: encoded)
    }

    /// An http(s) URL when `text` looks like one ("apple.com", "https://x.y/z", "localhost:3000").
    public static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = URL(string: trimmed), url.host() != nil else { return nil }
            return url
        }
        guard let url = URL(string: "https://\(trimmed)"), let host = url.host() else { return nil }
        let labels = host.split(separator: ".")
        let isLocal = host == "localhost" && url.port != nil
        let isDomain = labels.count >= 2 && labels.allSatisfy { !$0.isEmpty }
            && (labels.last.map { $0.count >= 2 && $0.allSatisfy(\.isLetter) } ?? false)
        let isIPv4 = labels.count == 4 && labels.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
        guard isLocal || isDomain || isIPv4 else { return nil }
        return isLocal || isIPv4 ? URL(string: "http://\(trimmed)") : url
    }
}
