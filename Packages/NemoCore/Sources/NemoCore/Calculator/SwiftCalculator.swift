import Foundation

/// Nemo's built-in calculator: arithmetic, percentages, functions, unit and currency
/// conversion (Foundation `Measurement` units, ECB rates) and time zones.
public struct SwiftCalculator: CalculatorEngine {
    public init() {}

    public func evaluate(_ query: String, context: CalculatorContext) -> CalculatorResult? {
        var text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 200 else { return nil }
        if text.hasSuffix("=") { text.removeLast() }
        if let range = text.range(of: #"^(what is|what's|calc|calculate)\s+"#, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        if text.hasSuffix("?") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }

        if let time = TimeZoneCalculator.evaluate(text, context: context) {
            return CalculatorResult(
                kind: time.kind, input: query, inputLabel: time.inputLabel,
                output: time.output, outputLabel: time.outputLabel, copyValue: time.copyValue
            )
        }

        guard let tokens = try? CalcLexer.tokenize(text), !tokens.isEmpty else { return nil }
        // A lone word is almost always a search, except math constants.
        if tokens.count == 1, case .ident(let name) = tokens[0], name.count < 2 || CalcParser.constants[name] == nil { return nil }
        if tokens.count == 1, case .number = tokens[0] { return nil }

        guard let (quantity, explicitTarget, sawOperation) = evaluateTokens(tokens, rates: context.rates) else { return nil }
        guard quantity.value.isFinite, !quantity.isPercent else { return nil }

        var result = quantity
        // Conversions like 32 °F → °C leave floating-point dust behind.
        if !quantity.unit.isNone, abs(result.value) < 1e-9 { result.value = 0 }
        var converted = explicitTarget
        if !explicitTarget, case .currency(let code) = quantity.unit,
           let target = context.defaultCurrency, target != code, context.rates?.contains(target) == true,
           let value = context.rates?.convert(quantity.value, from: code, to: target) {
            result = Quantity(value: value, unit: .currency(target))
            converted = true
        }

        // "5 km" alone or "-3" isn't a calculation worth showing.
        guard sawOperation || converted else { return nil }

        return format(result, input: query, isConversion: converted, locale: context.locale)
    }

    /// Evaluates `tokens`, splitting off a trailing "to <unit>" when present.
    private func evaluateTokens(_ tokens: [CalcToken], rates: CurrencyRates?) -> (Quantity, Bool, Bool)? {
        for index in tokens.indices.reversed() where index > 0 {
            let isKeyword: Bool = switch tokens[index] {
            case .ident(let word): CalcParser.conversionKeywords.contains(word)
            case .op("="): true
            default: false
            }
            guard isKeyword else { continue }
            guard let target = CalcParser.parseTarget(tokens[(index + 1)...], rates: rates) else { continue }
            var parser = CalcParser(tokens: Array(tokens[..<index]), rates: rates)
            guard let value = try? parser.parseAll(), let converted = try? parser.convert(value, to: target) else { continue }
            return (converted, true, parser.sawOperation)
        }
        var parser = CalcParser(tokens: tokens, rates: rates)
        guard let value = try? parser.parseAll() else { return nil }
        return (value, false, parser.sawOperation)
    }

    private func format(_ q: Quantity, input: String, isConversion: Bool, locale: Locale) -> CalculatorResult {
        let number = Self.formatNumber(q.value, locale: locale, grouping: true)
        let plain = Self.formatNumber(q.value, locale: locale, grouping: false)
        switch q.unit {
        case .none:
            return CalculatorResult(kind: .math, input: input, inputLabel: "Expression", output: number, outputLabel: "Result", copyValue: plain)
        case .dimension(let unit):
            return CalculatorResult(
                kind: .unit, input: input, inputLabel: isConversion ? "From" : "Expression",
                output: "\(number) \(unit.symbol)", outputLabel: Self.unitName(unit, locale: locale), copyValue: plain
            )
        case .currency(let code):
            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .currency
            formatter.currencyCode = code
            let output = formatter.string(from: q.value as NSNumber) ?? "\(number) \(code)"
            return CalculatorResult(
                kind: .currency, input: input, inputLabel: isConversion ? "From" : "Expression",
                output: output, outputLabel: code, copyValue: Self.formatNumber(q.value, locale: locale, grouping: false, maxFraction: 2)
            )
        }
    }

    static func formatNumber(_ value: Double, locale: Locale, grouping: Bool, maxFraction: Int? = nil) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.usesGroupingSeparator = grouping
        let magnitude = abs(value)
        if magnitude != 0, magnitude >= 1e15 || magnitude < 1e-9 {
            formatter.numberStyle = .scientific
            formatter.maximumSignificantDigits = 10
            formatter.usesSignificantDigits = true
        } else if let maxFraction {
            formatter.numberStyle = .decimal
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = maxFraction
        } else {
            formatter.numberStyle = .decimal
            formatter.usesSignificantDigits = true
            formatter.maximumSignificantDigits = 12
        }
        // Avoid "-0".
        let normalized = value == 0 ? 0 : value
        return formatter.string(from: normalized as NSNumber) ?? String(normalized)
    }

    private static func unitName(_ unit: Dimension, locale: Locale) -> String {
        let formatter = MeasurementFormatter()
        formatter.locale = locale
        formatter.unitOptions = .providedUnit
        formatter.unitStyle = .long
        let name = formatter.string(from: unit)
        return name.isEmpty ? unit.symbol : name.prefix(1).uppercased() + name.dropFirst()
    }
}
