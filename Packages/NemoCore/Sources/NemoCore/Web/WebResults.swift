import Foundation

/// One organic result from a web search API.
public struct WebResult: Sendable, Hashable, Codable {
    public let title: String
    public let url: String
    public let snippet: String

    public init(title: String, url: String, snippet: String) {
        self.title = title
        self.url = url
        self.snippet = snippet
    }

    public static let keyPrefix = "web.result."

    /// The URL's host without a leading `www.`.
    public var host: String {
        let host = URL(string: url)?.host() ?? url
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    public var searchItem: SearchItem {
        SearchItem(
            stableKey: Self.keyPrefix + url,
            title: title,
            subtitle: host,
            subtype: .directSearch,
            source: .browser,
            target: .url(url)
        )
    }
}

/// Settings needed to call a results API.
public struct WebResultsConfiguration: Sendable, Hashable {
    public var apiKey: String
    /// SearXNG instance URL.
    public var endpoint: String
    /// Google Programmable Search engine ID (`cx`).
    public var engineID: String

    public init(apiKey: String = "", endpoint: String = "", engineID: String = "") {
        self.apiKey = apiKey
        self.endpoint = endpoint
        self.engineID = engineID
    }
}

/// A web search API that returns results as JSON. No scraping: every provider is an official or self-hosted API.
public enum WebResultsProvider: String, Sendable, Hashable, CaseIterable, Identifiable {
    case brave
    case kagi
    case searxng
    case google

    public static let maxResults = 10

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .brave: "Brave Search"
        case .kagi: "Kagi"
        case .searxng: "SearXNG"
        case .google: "Google Programmable Search"
        }
    }

    public var needsAPIKey: Bool { self != .searxng }
    public var needsEndpoint: Bool { self == .searxng }
    public var needsEngineID: Bool { self == .google }

    /// Keychain account holding this provider's API key.
    public var keychainAccount: String { "webResults.\(rawValue)" }

    public func isConfigured(_ configuration: WebResultsConfiguration) -> Bool {
        (!needsAPIKey || !configuration.apiKey.isEmpty)
            && (!needsEndpoint || Self.endpointURL(configuration.endpoint) != nil)
            && (!needsEngineID || !configuration.engineID.isEmpty)
    }

    /// The HTTP request for `query`, or `nil` when the query is empty or configuration is missing.
    public func request(for query: String, configuration: WebResultsConfiguration) -> URLRequest? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, isConfigured(configuration) else { return nil }
        var components: URLComponents?
        var headers = ["Accept": "application/json"]
        switch self {
        case .brave:
            components = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")
            components?.queryItems = [.init(name: "q", value: trimmed), .init(name: "count", value: "\(Self.maxResults)")]
            headers["X-Subscription-Token"] = configuration.apiKey
        case .kagi:
            components = URLComponents(string: "https://kagi.com/api/v0/search")
            components?.queryItems = [.init(name: "q", value: trimmed), .init(name: "limit", value: "\(Self.maxResults)")]
            headers["Authorization"] = "Bot \(configuration.apiKey)"
        case .searxng:
            guard let base = Self.endpointURL(configuration.endpoint) else { return nil }
            components = URLComponents(url: base.appending(path: "search"), resolvingAgainstBaseURL: false)
            components?.queryItems = [.init(name: "q", value: trimmed), .init(name: "format", value: "json")]
            if !configuration.apiKey.isEmpty { headers["Authorization"] = "Bearer \(configuration.apiKey)" }
        case .google:
            components = URLComponents(string: "https://www.googleapis.com/customsearch/v1")
            components?.queryItems = [
                .init(name: "key", value: configuration.apiKey),
                .init(name: "cx", value: configuration.engineID),
                .init(name: "q", value: trimmed),
                .init(name: "num", value: "\(Self.maxResults)"),
            ]
        }
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        return request
    }

    /// Results from a response body: http(s) only, unique by URL, plain-text snippets, at most `limit`.
    public func parse(_ data: Data, limit: Int = maxResults) -> [WebResult] {
        guard limit > 0 else { return [] }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let rows: [[String: Any]]
        let keys: (title: String, url: String, snippet: String)
        switch self {
        case .brave:
            rows = (json["web"] as? [String: Any])?["results"] as? [[String: Any]] ?? []
            keys = ("title", "url", "description")
        case .kagi:
            // `t == 0` marks a search result; other types are related searches.
            rows = (json["data"] as? [[String: Any]] ?? []).filter { ($0["t"] as? Int ?? 0) == 0 }
            keys = ("title", "url", "snippet")
        case .searxng:
            rows = json["results"] as? [[String: Any]] ?? []
            keys = ("title", "url", "content")
        case .google:
            rows = json["items"] as? [[String: Any]] ?? []
            keys = ("title", "link", "snippet")
        }
        var seen: Set<String> = []
        var results: [WebResult] = []
        for row in rows {
            guard let url = row[keys.url] as? String, let scheme = URL(string: url)?.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", seen.insert(url).inserted else { continue }
            let title = Self.plainText(row[keys.title] as? String ?? "")
            results.append(WebResult(
                title: title.isEmpty ? url : title,
                url: url,
                snippet: Self.plainText(row[keys.snippet] as? String ?? "")
            ))
            if results.count == limit { break }
        }
        return results
    }

    /// Validates an API response without exposing response bodies or credentials in errors.
    public func validatedResults(_ data: Data, status: Int) throws -> [WebResult] {
        switch status {
        case 200: break
        case 401, 403:
            throw WebSearchError("Search authorization failed. Check your API key and provider access in Settings › Browser & Web.")
        case 402, 429:
            throw WebSearchError("Search quota or rate limit reached. Check your provider's billing or try again later.")
        case 500...599:
            throw WebSearchError("The search provider is temporarily unavailable. Try again later.")
        default:
            throw WebSearchError("The search provider rejected the request (HTTP \(status)). Check your web search settings.")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["error"] == nil else {
            throw WebSearchError("The search provider returned an invalid response.")
        }
        let valid: Bool
        switch self {
        case .brave:
            // Brave may omit `web` when no web results were found.
            valid = json["web"] == nil
                ? json["query"] is [String: Any]
                : (json["web"] as? [String: Any])?["results"] is [[String: Any]]
        case .kagi: valid = json["data"] is [[String: Any]]
        case .searxng: valid = json["results"] is [[String: Any]]
        case .google: valid = json["items"] is [[String: Any]] || json["searchInformation"] is [String: Any]
        }
        guard valid else { throw WebSearchError("The search provider returned an invalid response.") }
        return parse(data)
    }

    static func endpointURL(_ string: String) -> URL? {
        var trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host() != nil else { return nil }
        return url
    }

    /// Strips HTML tags, decodes common entities and collapses whitespace.
    static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "]
        for (entity, character) in entities { text = text.replacingOccurrences(of: entity, with: character) }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

public struct WebSearchError: LocalizedError, Sendable {
    public let errorDescription: String?

    public init(_ message: String) { errorDescription = message }
}
