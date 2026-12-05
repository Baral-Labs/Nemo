import Foundation

/// Evaluates free-form launcher input as math, unit/currency conversion or time-zone queries.
/// Implementations return `nil` for input that doesn't look like a calculation, so the
/// launcher can call them on every keystroke.
public protocol CalculatorEngine: Sendable {
    func evaluate(_ query: String, context: CalculatorContext) -> CalculatorResult?
}

public struct CalculatorContext: Sendable {
    public var now: Date
    public var timeZone: TimeZone
    public var locale: Locale
    public var rates: CurrencyRates?
    /// Currency that bare amounts like "100 usd" are converted into. `nil` disables auto-conversion.
    public var defaultCurrency: String?

    public init(
        now: Date = Date(),
        timeZone: TimeZone = .current,
        locale: Locale = .current,
        rates: CurrencyRates? = nil,
        defaultCurrency: String? = Locale.current.currency?.identifier
    ) {
        self.now = now
        self.timeZone = timeZone
        self.locale = locale
        self.rates = rates
        self.defaultCurrency = defaultCurrency?.uppercased()
    }
}

public struct CalculatorResult: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case math, unit, currency, time
    }

    public var kind: Kind
    public var input: String
    public var inputLabel: String
    /// Formatted for display, e.g. "3.10686 mi" or "€92.13".
    public var output: String
    public var outputLabel: String
    /// What "Copy Answer" puts on the clipboard: the number without grouping or unit.
    public var copyValue: String

    public init(kind: Kind, input: String, inputLabel: String, output: String, outputLabel: String, copyValue: String) {
        self.kind = kind
        self.input = input
        self.inputLabel = inputLabel
        self.output = output
        self.outputLabel = outputLabel
        self.copyValue = copyValue
    }
}
