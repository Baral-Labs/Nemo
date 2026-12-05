import Foundation

enum CalcUnit {
    case none
    case dimension(Dimension)
    case currency(String)

    var isNone: Bool {
        if case .none = self { return true }
        return false
    }
}

struct Quantity {
    var value: Double
    var unit: CalcUnit = .none
    var isPercent = false
}

/// Recursive-descent evaluator.
///
///     expression := term (("+" | "-" | "plus" | "minus") term)*
///     term       := unary (("*" | "/" | "x" | "times" | "mod" | "of" | "off" | implicit) unary)*
///     unary      := ("-" | "+") unary | power
///     power      := postfix ("^" unary)?
///     postfix    := primary ("%" | "!" | unit)*
///     primary    := number | currency primary | constant | function "(" args ")" | function unary | "(" expression ")"
struct CalcParser {
    private let tokens: [CalcToken]
    private var pos = 0
    private let rates: CurrencyRates?
    /// Set when the input contains anything other than a bare number.
    private(set) var sawOperation = false

    init(tokens: [CalcToken], rates: CurrencyRates?) {
        self.tokens = tokens
        self.rates = rates
    }

    static let conversionKeywords: Set<String> = ["to", "in", "as", "into"]

    static let constants: [String: Double] = [
        "pi": .pi, "e": M_E, "tau": 2 * .pi, "phi": (1 + 5.squareRoot()) / 2,
    ]

    static let functions: [String: @Sendable ([Double]) -> Double?] = [
        "sqrt": { $0.count == 1 ? $0[0].squareRoot() : nil },
        "cbrt": { $0.count == 1 ? cbrt($0[0]) : nil },
        "abs": { $0.count == 1 ? abs($0[0]) : nil },
        "sin": { $0.count == 1 ? sin($0[0]) : nil },
        "cos": { $0.count == 1 ? cos($0[0]) : nil },
        "tan": { $0.count == 1 ? tan($0[0]) : nil },
        "asin": { $0.count == 1 ? asin($0[0]) : nil },
        "acos": { $0.count == 1 ? acos($0[0]) : nil },
        "atan": { $0.count == 1 ? atan($0[0]) : nil },
        "ln": { $0.count == 1 ? log($0[0]) : nil },
        "log": { $0.count == 1 ? log10($0[0]) : ($0.count == 2 ? log($0[1]) / log($0[0]) : nil) },
        "log2": { $0.count == 1 ? log2($0[0]) : nil },
        "log10": { $0.count == 1 ? log10($0[0]) : nil },
        "exp": { $0.count == 1 ? exp($0[0]) : nil },
        "round": { $0.count == 1 ? $0[0].rounded() : nil },
        "floor": { $0.count == 1 ? floor($0[0]) : nil },
        "ceil": { $0.count == 1 ? ceil($0[0]) : nil },
        "min": { $0.isEmpty ? nil : $0.min() },
        "max": { $0.isEmpty ? nil : $0.max() },
    ]

    // MARK: - Entry points

    /// Parses the whole token stream as one expression.
    mutating func parseAll() throws -> Quantity {
        let result = try parseExpression()
        guard pos == tokens.count else { throw CalcError() }
        return result
    }

    /// Parses `tokens` as a conversion target such as `mi`, `km/h`, `sq ft`, `eur` or `$`.
    static func parseTarget(_ tokens: ArraySlice<CalcToken>, rates: CurrencyRates?) -> CalcUnit? {
        if tokens.count == 1, case .currency(let code) = tokens.first!, rates?.contains(code) == true {
            return .currency(code)
        }
        var words: [String] = []
        for token in tokens {
            guard case .ident(let word) = token else { return nil }
            words.append(word)
        }
        guard !words.isEmpty, words.count <= 3 else { return nil }
        let joined = words.joined(separator: " ")
        if let unit = CalcUnits.lookup(joined) { return .dimension(unit) }
        if words.count == 1, let code = CalcCurrencies.code(for: joined, rates: rates) { return .currency(code) }
        return nil
    }

    // MARK: - Grammar

    private mutating func parseExpression() throws -> Quantity {
        var lhs = try parseTerm()
        while let token = current {
            let isPlus = token == .op("+") || token == .ident("plus")
            let isMinus = token == .op("-") || token == .ident("minus")
            guard isPlus || isMinus else { break }
            advance()
            sawOperation = true
            var rhs = try parseTerm()
            if isMinus { rhs.value = -rhs.value }
            lhs = try add(lhs, rhs)
        }
        return lhs
    }

    private mutating func parseTerm() throws -> Quantity {
        var lhs = try parseUnary()
        while let token = current {
            switch token {
            case .op("*"), .ident("x"), .ident("times"):
                advance()
                sawOperation = true
                lhs = try multiply(lhs, try parseUnary())
            case .op("/"):
                advance()
                sawOperation = true
                lhs = try divide(lhs, try parseUnary())
            case .ident("mod"):
                advance()
                sawOperation = true
                let rhs = try parseUnary()
                guard rhs.unit.isNone, rhs.value != 0 else { throw CalcError() }
                lhs = Quantity(value: lhs.value.truncatingRemainder(dividingBy: rhs.value), unit: lhs.unit)
            case .ident("of") where lhs.isPercent:
                advance()
                sawOperation = true
                var rhs = try parseUnary()
                rhs.value *= lhs.value
                lhs = rhs
            case .ident("off") where lhs.isPercent:
                advance()
                sawOperation = true
                var rhs = try parseUnary()
                rhs.value *= 1 - lhs.value
                lhs = rhs
            case .op("("):
                sawOperation = true
                lhs = try multiply(lhs, try parseUnary())
            case .ident(let name) where Self.constants[name] != nil || Self.functions[name] != nil:
                sawOperation = true
                lhs = try multiply(lhs, try parseUnary())
            case .number where isDimension(lhs.unit):
                // Compound quantities such as "5 ft 3 in" or "1 h 30 min" add up.
                let saved = pos
                let rhs = try parseUnary()
                guard case .dimension(let a) = lhs.unit, case .dimension(let b) = rhs.unit, CalcUnits.compatible(a, b) else {
                    pos = saved
                    return lhs
                }
                sawOperation = true
                lhs = try add(lhs, rhs)
            default:
                return lhs
            }
        }
        return lhs
    }

    private func isDimension(_ unit: CalcUnit) -> Bool {
        if case .dimension = unit { return true }
        return false
    }

    private mutating func parseUnary() throws -> Quantity {
        if current == .op("-") {
            advance()
            var q = try parseUnary()
            q.value = -q.value
            return q
        }
        if current == .op("+") {
            advance()
            return try parseUnary()
        }
        return try parsePower()
    }

    private mutating func parsePower() throws -> Quantity {
        let base = try parsePostfix()
        guard current == .op("^") else { return base }
        advance()
        sawOperation = true
        let exponent = try parseUnary()
        guard base.unit.isNone, exponent.unit.isNone else { throw CalcError() }
        return Quantity(value: pow(base.value, exponent.value))
    }

    private mutating func parsePostfix() throws -> Quantity {
        var q = try parsePrimary()
        while let token = current {
            if token == .op("%") {
                advance()
                sawOperation = true
                q.value /= 100
                q.isPercent = true
            } else if token == .op("!") {
                advance()
                sawOperation = true
                guard q.unit.isNone, q.value >= 0, q.value <= 170, q.value == q.value.rounded() else { throw CalcError() }
                q.value = (1...max(1, Int(q.value))).reduce(1.0) { $0 * Double($1) }
            } else if q.unit.isNone, !q.isPercent, let (unit, length) = unitAhead() {
                pos += length
                q.unit = unit
            } else {
                break
            }
        }
        return q
    }

    private mutating func parsePrimary() throws -> Quantity {
        guard let token = current else { throw CalcError() }
        switch token {
        case .number(let value):
            advance()
            return Quantity(value: value)
        case .currency(let code):
            advance()
            var q = try parsePostfix()
            guard q.unit.isNone, rates?.contains(code) == true else { throw CalcError() }
            q.unit = .currency(code)
            return q
        case .op("("):
            advance()
            let q = try parseExpression()
            guard current == .op(")") else { throw CalcError() }
            advance()
            return q
        case .ident(let name):
            if let code = CalcCurrencies.code(for: name, rates: rates) {
                advance()
                var q = try parsePostfix()
                guard q.unit.isNone else { throw CalcError() }
                q.unit = .currency(code)
                return q
            }
            if let constant = Self.constants[name] {
                advance()
                sawOperation = true
                return Quantity(value: constant)
            }
            if let function = Self.functions[name] {
                advance()
                sawOperation = true
                var args: [Double] = []
                if current == .op("(") {
                    advance()
                    if current != .op(")") {
                        while true {
                            let arg = try parseExpression()
                            guard arg.unit.isNone else { throw CalcError() }
                            args.append(arg.value)
                            if current == .op(",") { advance() } else { break }
                        }
                    }
                    guard current == .op(")") else { throw CalcError() }
                    advance()
                } else {
                    let arg = try parseUnary()
                    guard arg.unit.isNone else { throw CalcError() }
                    args.append(arg.value)
                }
                guard let value = function(args) else { throw CalcError() }
                return Quantity(value: value)
            }
            throw CalcError()
        default:
            throw CalcError()
        }
    }

    // MARK: - Helpers

    private var current: CalcToken? { pos < tokens.count ? tokens[pos] : nil }

    private mutating func advance() { pos += 1 }

    /// Matches the longest unit name (up to three words) or currency at the cursor.
    private func unitAhead() -> (CalcUnit, Int)? {
        if case .currency(let code) = current, rates?.contains(code) == true {
            return (.currency(code), 1)
        }
        for length in stride(from: 3, through: 1, by: -1) where pos + length <= tokens.count {
            var words: [String] = []
            for token in tokens[pos..<(pos + length)] {
                guard case .ident(let word) = token else { break }
                words.append(word)
            }
            guard words.count == length else { continue }
            let joined = words.joined(separator: " ")
            if let unit = CalcUnits.lookup(joined) { return (.dimension(unit), length) }
            if length == 1, let code = CalcCurrencies.code(for: joined, rates: rates) { return (.currency(code), 1) }
        }
        return nil
    }

    func convert(_ q: Quantity, to target: CalcUnit) throws -> Quantity {
        switch (q.unit, target) {
        case (.dimension(let from), .dimension(let to)) where CalcUnits.compatible(from, to):
            return Quantity(value: CalcUnits.convert(q.value, from: from, to: to), unit: target)
        case (.currency(let from), .currency(let to)):
            guard let value = rates?.convert(q.value, from: from, to: to) else { throw CalcError() }
            return Quantity(value: value, unit: target)
        default:
            throw CalcError()
        }
    }

    private func add(_ a: Quantity, _ b: Quantity) throws -> Quantity {
        if b.isPercent, !a.isPercent {
            return Quantity(value: a.value * (1 + b.value), unit: a.unit)
        }
        switch (a.unit, b.unit) {
        case (.none, .none):
            return Quantity(value: a.value + b.value, isPercent: a.isPercent && b.isPercent)
        case (.none, _):
            return Quantity(value: a.value + b.value, unit: b.unit)
        case (_, .none):
            return Quantity(value: a.value + b.value, unit: a.unit)
        default:
            let converted = try convert(b, to: a.unit)
            return Quantity(value: a.value + converted.value, unit: a.unit)
        }
    }

    private func multiply(_ a: Quantity, _ b: Quantity) throws -> Quantity {
        switch (a.unit, b.unit) {
        case (.none, _):
            return Quantity(value: a.value * b.value, unit: b.unit, isPercent: a.isPercent && b.isPercent)
        case (_, .none):
            return Quantity(value: a.value * b.value, unit: a.unit)
        default:
            throw CalcError()
        }
    }

    private func divide(_ a: Quantity, _ b: Quantity) throws -> Quantity {
        guard b.value != 0 else { throw CalcError() }
        switch (a.unit, b.unit) {
        case (_, .none):
            return Quantity(value: a.value / b.value, unit: a.unit)
        case (.none, _):
            throw CalcError()
        default:
            // Same-dimension ratio: 1 km / 100 m = 10
            let converted = try convert(b, to: a.unit)
            return Quantity(value: a.value / converted.value)
        }
    }
}
