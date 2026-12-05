import Foundation
import OSLog
import NemoCore

/// Keeps ECB reference exchange rates cached on disk and refreshes them at most every few hours.
@MainActor
final class CurrencyRatesStore {
    private(set) var rates: CurrencyRates?
    private var lastFetch: Date?
    private var isFetching = false
    private let refreshInterval: TimeInterval = 6 * 60 * 60
    private let url = AppPaths.supportDirectory.appending(path: "currency-rates.json")
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "CurrencyRates")

    init() {
        if let data = try? Data(contentsOf: url), let cached = try? JSONDecoder().decode(CurrencyRates.self, from: data) {
            rates = cached
            lastFetch = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }

    /// Fetches fresh rates if the cache is missing or stale. Safe to call often.
    func refreshIfNeeded() {
        guard !isFetching else { return }
        if let lastFetch, Date().timeIntervalSince(lastFetch) < refreshInterval { return }
        isFetching = true
        Task {
            defer { isFetching = false }
            do {
                let (data, response) = try await URLSession.shared.data(from: CurrencyRates.ecbDailyURL)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let xml = String(data: data, encoding: .utf8),
                      let parsed = CurrencyRates.parseECB(xml) else {
                    logger.error("Unexpected ECB response")
                    lastFetch = Date()
                    return
                }
                rates = parsed
                lastFetch = Date()
                try JSONEncoder().encode(parsed).write(to: url, options: .atomic)
                logger.info("Updated \(parsed.rates.count) exchange rates for \(parsed.date ?? "?", privacy: .public)")
            } catch {
                logger.error("Failed to fetch exchange rates: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
