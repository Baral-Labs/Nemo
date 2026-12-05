import Foundation

/// Text normalization shared by ranking and input history.
public enum SearchText {
    /// NFKD, strip combining marks, lowercase, collapse non letter/number runs to one space, trim.
    public static func normalize(_ value: String) -> String {
        normalizeASCII(value) ?? normalizeUnicode(value)
    }

    /// Fast path with the same result as `normalizeUnicode` for pure-ASCII input; nil otherwise.
    static func normalizeASCII(_ value: String) -> String? {
        var output: [UInt8] = []
        output.reserveCapacity(value.utf8.count)
        var pendingSpace = false
        for byte in value.utf8 {
            let lowered: UInt8
            switch byte {
            case 0x80...: return nil
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): lowered = byte + 32
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"): lowered = byte
            default:
                pendingSpace = true
                continue
            }
            if pendingSpace, !output.isEmpty { output.append(UInt8(ascii: " ")) }
            pendingSpace = false
            output.append(lowered)
        }
        return String(decoding: output, as: UTF8.self)
    }

    static func normalizeUnicode(_ value: String) -> String {
        var output = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in value.decomposedStringWithCompatibilityMapping.unicodeScalars where !isMark(scalar) {
            for lowered in String(scalar).lowercased().unicodeScalars where !isMark(lowered) {
                if isLetterOrNumber(lowered) {
                    if pendingSpace, !output.isEmpty { output.append(" ") }
                    pendingSpace = false
                    output.append(lowered)
                } else {
                    pendingSpace = true
                }
            }
        }
        return String(output)
    }

    /// Normalized text with all spaces removed.
    public static func compact(_ value: String) -> String {
        normalize(value).replacingOccurrences(of: " ", with: "")
    }

    public static func tokenize(_ value: String) -> [String] {
        let normalized = normalize(value)
        return normalized.isEmpty ? [] : normalized.split(separator: " ").map(String.init)
    }

    /// Key used for adaptive input history (normalized, at most 120 characters).
    public static func inputHistoryKey(_ query: String) -> String {
        String(normalize(query).prefix(120))
    }

    static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        default:
            return false
        }
    }
}
