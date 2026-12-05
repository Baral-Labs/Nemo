import Foundation

/// Exchange rates relative to `base` (ECB publishes EUR-based daily reference rates).
public struct CurrencyRates: Sendable, Codable, Hashable {
    public var base: String
    public var rates: [String: Double]
    /// Publication date as reported by the source (yyyy-MM-dd).
    public var date: String?

    public static let ecbDailyURL = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!

    public init(base: String, rates: [String: Double], date: String? = nil) {
        self.base = base.uppercased()
        self.rates = Dictionary(uniqueKeysWithValues: rates.map { ($0.key.uppercased(), $0.value) })
        self.date = date
    }

    public var currencyCodes: Set<String> {
        Set(rates.keys).union([base])
    }

    public func contains(_ code: String) -> Bool {
        currencyCodes.contains(code.uppercased())
    }

    public func convert(_ amount: Double, from: String, to: String) -> Double? {
        guard let fromRate = rate(from), let toRate = rate(to), fromRate > 0 else { return nil }
        return amount / fromRate * toRate
    }

    private func rate(_ code: String) -> Double? {
        let code = code.uppercased()
        return code == base ? 1 : rates[code]
    }

    /// Parses the ECB `eurofxref-daily.xml` feed.
    public static func parseECB(_ xml: String) -> CurrencyRates? {
        let cube = /currency=['"]([A-Z]{3})['"]\s+rate=['"]([0-9.]+)['"]/
        var rates: [String: Double] = [:]
        for match in xml.matches(of: cube) {
            if let value = Double(match.2) { rates[String(match.1)] = value }
        }
        guard !rates.isEmpty else { return nil }
        let date = xml.firstMatch(of: /time=['"](\d{4}-\d{2}-\d{2})['"]/).map { String($0.1) }
        return CurrencyRates(base: "EUR", rates: rates, date: date)
    }
}
