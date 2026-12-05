import Foundation

enum CalcToken: Equatable {
    case number(Double)
    case ident(String)
    case op(Character)
    case currency(String)
}

struct CalcError: Error {}

enum CalcLexer {
    static func tokenize(_ input: String) throws -> [CalcToken] {
        let chars = Array(input)
        var tokens: [CalcToken] = []
        var i = 0

        func peek(_ offset: Int = 0) -> Character? {
            i + offset < chars.count ? chars[i + offset] : nil
        }

        while i < chars.count {
            let c = chars[i]

            if c.isWhitespace {
                i += 1
                continue
            }

            if c.isASCII, c.isNumber || (c == "." && peek(1)?.isASCIIDigit == true) {
                tokens.append(.number(try lexNumber(chars, &i)))
                continue
            }

            if let code = CalcCurrencies.symbols[c] {
                tokens.append(.currency(code))
                i += 1
                continue
            }

            // "2x3" / "(1+1)x4": an x glued to an operand is multiplication, not an identifier.
            if c == "x" || c == "X", let next = peek(1), next.isASCIIDigit || next == "." || next == "(" {
                switch tokens.last {
                case .number?, .op(")")?:
                    tokens.append(.op("*"))
                    i += 1
                    continue
                default:
                    break
                }
            }

            if c.isLetter || c == "°" || c == "µ" {
                var ident = ""
                while let ch = peek(), ch.isLetter || ch.isASCIIDigit || "°µ²³".contains(ch) {
                    ident.append(ch)
                    i += 1
                }
                // Compound units written with a slash: km/h, m/s, l/100km.
                if peek() == "/", let next = peek(1), next.isLetter || next.isASCIIDigit {
                    var j = i + 1
                    var rest = ""
                    while j < chars.count, chars[j].isLetter || chars[j].isASCIIDigit {
                        rest.append(chars[j])
                        j += 1
                    }
                    if CalcUnits.isUnit("\(ident)/\(rest)") {
                        ident = "\(ident)/\(rest)"
                        i = j
                    }
                }
                tokens.append(.ident(ident.lowercased()))
                continue
            }

            switch c {
            case "+", "-", "/", "^", "%", "!", "(", ")", ",", "=":
                tokens.append(.op(c))
            case "*":
                if peek(1) == "*" {
                    tokens.append(.op("^"))
                    i += 1
                } else {
                    tokens.append(.op("*"))
                }
            case "×", "·", "⋅":
                tokens.append(.op("*"))
            case "÷":
                tokens.append(.op("/"))
            case "−", "–":
                tokens.append(.op("-"))
            case "π":
                tokens.append(.ident("pi"))
            default:
                throw CalcError()
            }
            i += 1
        }
        return tokens
    }

    private static func lexNumber(_ chars: [Character], _ i: inout Int) throws -> Double {
        func at(_ index: Int) -> Character? { index < chars.count ? chars[index] : nil }

        // Hex / binary / octal literals.
        if chars[i] == "0", let prefix = at(i + 1)?.lowercased(), let radix = ["x": 16, "b": 2, "o": 8][prefix] {
            var j = i + 2
            var digits = ""
            while let ch = at(j), ch.isHexDigit {
                digits.append(ch)
                j += 1
            }
            if !digits.isEmpty, let value = Int(digits, radix: radix), at(j)?.isLetter != true {
                i = j
                return Double(value)
            }
        }

        var text = ""
        var seenDot = false
        let groupedEnd = groupingEnd(chars, from: i)
        while let ch = at(i) {
            if ch.isASCIIDigit {
                text.append(ch)
            } else if ch == ".", !seenDot, at(i + 1)?.isASCIIDigit == true || text.isEmpty == false {
                seenDot = true
                text.append(ch)
            } else if ch == ",", !seenDot, let groupedEnd, i < groupedEnd {
                // Western (1,000,000) and Indian (10,00,000) grouping.
            } else {
                break
            }
            i += 1
        }

        // Scientific notation: 1e6, 2.5E-3
        if let e = at(i), e == "e" || e == "E" {
            var j = i + 1
            var exp = ""
            if let sign = at(j), sign == "+" || sign == "-" {
                exp.append(sign)
                j += 1
            }
            var hasDigits = false
            while let ch = at(j), ch.isASCIIDigit {
                exp.append(ch)
                hasDigits = true
                j += 1
            }
            if hasDigits, at(j)?.isLetter != true {
                text += "e" + exp
                i = j
            }
        }

        guard var value = Double(text) else { throw CalcError() }

        // "5k" = 5000 when the k isn't the start of a word (kg, km, …).
        if at(i) == "k", at(i + 1)?.isLetter != true {
            value *= 1000
            i += 1
        }
        return value
    }

    private static func groupingEnd(_ chars: [Character], from start: Int) -> Int? {
        var end = start
        while end < chars.count, chars[end].isASCIIDigit || chars[end] == "," { end += 1 }
        let groups = String(chars[start..<end]).split(separator: ",", omittingEmptySubsequences: false)
        guard groups.count > 1, let first = groups.first, let last = groups.last,
              !first.isEmpty, last.count == 3 else { return nil }
        let middle = groups.dropFirst().dropLast()
        let western = first.count <= 3 && middle.allSatisfy { $0.count == 3 }
        let indian = first.count <= 2 && middle.allSatisfy { $0.count == 2 }
        return western || indian ? end : nil
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
