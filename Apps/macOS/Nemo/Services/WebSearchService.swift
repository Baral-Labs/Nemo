import Foundation
import OSLog
import NemoCore

private final class SearchRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Do not forward API credentials to redirects.
        completionHandler(nil)
    }
}

/// Bang catalog, bang usage frecency, and live search suggestions for the web scope.
@MainActor
final class WebSearchService {
    static let shared = WebSearchService()

    let catalog = BangCatalog()
    private(set) var usage: [String: BangUsage]
    private var cache: [String: [String]] = [:]
    private var resultsCache: [String: [WebResult]] = [:]
    private var resultsDates: [String: Date] = [:]
    private var configurations: [WebResultsProvider: WebResultsConfiguration] = [:]
    private let session: URLSession
    private let resultsSession: URLSession
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "WebSearch")

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        session = URLSession(configuration: configuration)
        let resultsConfiguration = configuration.copy() as! URLSessionConfiguration
        resultsConfiguration.timeoutIntervalForRequest = 6
        resultsConfiguration.timeoutIntervalForResource = 15
        resultsSession = URLSession(configuration: resultsConfiguration, delegate: SearchRedirectPolicy(), delegateQueue: nil)
        let data = UserDefaults.standard.data(forKey: Preferences.Key.bangUsage)
        usage = data.flatMap { try? JSONDecoder().decode([String: BangUsage].self, from: $0) } ?? [:]
    }

    /// Bumps a bang's frecency when one of its searches is opened.
    func recordUse(of item: SearchItem) {
        guard item.stableKey.hasPrefix(WebBang.searchKeyPrefix) || item.stableKey.hasPrefix("web.suggest."),
              let accessory = item.accessory, accessory.hasPrefix("!"),
              let bang = catalog.bang(named: accessory) else { return }
        usage[bang.key] = (usage[bang.key] ?? BangUsage()).recordingUse(at: .now)
        if let data = try? JSONEncoder().encode(usage) {
            UserDefaults.standard.set(data, forKey: Preferences.Key.bangUsage)
        }
    }

    /// Cached suggestions, if this exact request was answered before.
    func cachedSuggestions(_ source: SuggestionSource, query: String) -> [String]? {
        cache[Self.cacheKey(source, query)]
    }

    /// Fetches suggestions; returns `[]` on any failure or when the calling task is cancelled.
    func suggestions(_ source: SuggestionSource, query: String) async -> [String] {
        let key = Self.cacheKey(source, query)
        if let cached = cache[key] { return cached }
        guard let url = source.url(for: query) else { return [] }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let results = source.parse(data, query: query)
            if cache.count > 200 { cache.removeAll() }
            cache[key] = results
            return results
        } catch {
            if (error as? URLError)?.code != .cancelled {
                logger.debug("Suggestions failed: \(error.localizedDescription, privacy: .public)")
            }
            return []
        }
    }

    /// The configured results provider, if results are on and it has everything it needs.
    var resultsProvider: WebResultsProvider? {
        guard let provider = Preferences.webResultsProvider,
              provider.isConfigured(configuration(for: provider)) else { return nil }
        return provider
    }

    /// Drops cached keys and results after the results settings change.
    func resultsSettingsChanged() {
        configurations.removeAll()
        resultsCache.removeAll()
        resultsDates.removeAll()
    }

    func cachedResults(_ provider: WebResultsProvider, query: String) -> [WebResult]? {
        let key = Self.resultsKey(provider, query)
        guard let date = resultsDates[key], Date().timeIntervalSince(date) < 300 else { return nil }
        return resultsCache[key]
    }

    /// Fetches results; returns `[]` on any failure or when the calling task is cancelled.
    func results(_ provider: WebResultsProvider, query: String) async -> [WebResult] {
        do {
            return try await searchResults(provider, query: query)
        } catch {
            return []
        }
    }

    /// Agent searches preserve errors rather than presenting failures as empty results.
    func searchResults(_ provider: WebResultsProvider, query: String) async throws -> [WebResult] {
        try Task.checkCancellation()
        let key = Self.resultsKey(provider, query)
        if let cached = cachedResults(provider, query: query) { return cached }
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WebSearchError("Enter a nonempty web search query.")
        }
        guard query.count <= 2_000 else { throw WebSearchError("The search query is too long (maximum 2,000 characters).") }
        guard let request = provider.request(for: query, configuration: configuration(for: provider)) else {
            throw WebSearchError("Configure your search provider and API key in Settings › Browser & Web.")
        }
        do {
            let (bytes, response) = try await resultsSession.bytes(for: request)
            defer { bytes.task.cancel() }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 {
                _ = try provider.validatedResults(Data(), status: status)
            }
            let data = try await Self.collect(bytes, limit: 2_000_000)
            try Task.checkCancellation()
            let results = try provider.validatedResults(data, status: status)
            if resultsCache.count > 100 {
                resultsCache.removeAll()
                resultsDates.removeAll()
            }
            resultsCache[key] = results
            resultsDates[key] = .now
            return results
        } catch let error as WebSearchError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut {
                throw WebSearchError("The search request timed out. Try again later.")
            }
            // Network errors can include the Google API key from the request URL.
            throw WebSearchError("Unable to reach the search provider. Check your connection and web search settings.")
        }
    }

    private func configuration(for provider: WebResultsProvider) -> WebResultsConfiguration {
        if let cached = configurations[provider] { return cached }
        let configuration = Preferences.webResultsConfiguration(for: provider)
        configurations[provider] = configuration
        return configuration
    }

    /// Drains a response off the main actor, in chunks rather than a resumption per byte, and
    /// stops as soon as the body passes `limit`.
    private nonisolated static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        var chunk = [UInt8]()
        chunk.reserveCapacity(16_384)
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count == 16_384 {
                data.append(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
                guard data.count <= limit else {
                    throw WebSearchError("The search provider returned a response that is too large.")
                }
            }
        }
        data.append(contentsOf: chunk)
        guard data.count <= limit else {
            throw WebSearchError("The search provider returned a response that is too large.")
        }
        return data
    }

    private static func resultsKey(_ provider: WebResultsProvider, _ query: String) -> String {
        "\(provider.rawValue):\(query.trimmingCharacters(in: .whitespaces).lowercased())"
    }

    private static func cacheKey(_ source: SuggestionSource, _ query: String) -> String {
        "\(source.rawValue):\(query.trimmingCharacters(in: .whitespaces).lowercased())"
    }
}
