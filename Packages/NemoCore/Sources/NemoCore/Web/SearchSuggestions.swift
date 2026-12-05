import Foundation

/// A keyless autocomplete endpoint for live web search suggestions.
public enum SuggestionSource: String, Sendable, Hashable, CaseIterable {
    case google
    case youtube
    case duckDuckGo
    case bing
    case wikipedia
    case npm

    public static let maxResults = 8

    /// The request for `query`, or `nil` when there is nothing to ask.
    public func url(for query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let template = switch self {
        case .google: "https://suggestqueries.google.com/complete/search?client=firefox&q={query}"
        case .youtube: "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q={query}"
        case .duckDuckGo: "https://duckduckgo.com/ac/?type=list&q={query}"
        case .bing: "https://api.bing.com/osjson.aspx?query={query}"
        case .wikipedia: "https://en.wikipedia.org/w/api.php?action=opensearch&format=json&limit=\(Self.maxResults)&search={query}"
        case .npm: "https://registry.npmjs.org/-/v1/search?size=\(Self.maxResults)&text={query}"
        }
        return URL(string: WebSearch.fill(template, with: trimmed))
    }

    /// Suggestions from a response body: unique (ignoring case), without the query itself, at most `limit`.
    public func parse(_ data: Data, query: String, limit: Int = maxResults) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let raw: [Any]
        switch self {
        case .npm:
            let objects = (json as? [String: Any])?["objects"] as? [[String: Any]] ?? []
            raw = objects.compactMap { ($0["package"] as? [String: Any])?["name"] }
        default:
            // OpenSearch format: ["typed", ["suggestion 1", "suggestion 2", …], …]
            raw = (json as? [Any])?.dropFirst().first as? [Any] ?? []
        }
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        var seen: Set<String> = [typed]
        var results: [String] = []
        for case let text as String in raw {
            let suggestion = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !suggestion.isEmpty, seen.insert(suggestion.lowercased()).inserted else { continue }
            results.append(suggestion)
            if results.count == limit { break }
        }
        return results
    }
}

extension WebSearchEngine {
    /// Kagi's autocomplete needs a session, so it borrows DuckDuckGo's.
    public var suggestions: SuggestionSource {
        switch id {
        case WebSearchEngine.duckDuckGo.id, WebSearchEngine.kagi.id: .duckDuckGo
        case WebSearchEngine.bing.id: .bing
        default: .google
        }
    }

    /// Runs this engine's search for one suggestion.
    public func suggestionItem(_ suggestion: String) -> SearchItem {
        SearchItem(
            stableKey: "web.suggest.\(suggestion.lowercased())",
            title: suggestion,
            subtype: .directSearch,
            target: .url(url(for: suggestion)),
            symbolName: "magnifyingglass"
        )
    }
}

extension WebBang {
    /// Runs this bang's search for one suggestion.
    public func suggestionItem(_ suggestion: String) -> SearchItem {
        SearchItem(
            stableKey: "web.suggest.\(key).\(suggestion.lowercased())",
            title: suggestion,
            subtitle: name,
            subtype: .directSearch,
            target: .url(url(for: suggestion)),
            symbolName: "magnifyingglass",
            accessory: "!\(key)"
        )
    }
}
