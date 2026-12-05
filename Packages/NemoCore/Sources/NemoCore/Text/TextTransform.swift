import Foundation

/// Developer text transforms applied to the clipboard (or typed text) from the `tt` scope.
public enum TextTransform: String, CaseIterable, Sendable {
    case jsonPretty = "json-pretty"
    case jsonMinify = "json-minify"
    case base64Encode = "base64-encode"
    case base64Decode = "base64-decode"
    case urlEncode = "url-encode"
    case urlDecode = "url-decode"
    case uppercase
    case lowercase
    case titleCase = "title-case"
    case camelCase = "camel-case"
    case pascalCase = "pascal-case"
    case snakeCase = "snake-case"
    case kebabCase = "kebab-case"
    case constantCase = "constant-case"
    case trimWhitespace = "trim"
    case sortLines = "sort-lines"
    case uniqueLines = "unique-lines"
    case reverseLines = "reverse-lines"
    case countCharacters = "count"

    public var title: String {
        switch self {
        case .jsonPretty: "Format JSON"
        case .jsonMinify: "Minify JSON"
        case .base64Encode: "Base64 Encode"
        case .base64Decode: "Base64 Decode"
        case .urlEncode: "URL Encode"
        case .urlDecode: "URL Decode"
        case .uppercase: "UPPERCASE"
        case .lowercase: "lowercase"
        case .titleCase: "Title Case"
        case .camelCase: "camelCase"
        case .pascalCase: "PascalCase"
        case .snakeCase: "snake_case"
        case .kebabCase: "kebab-case"
        case .constantCase: "CONSTANT_CASE"
        case .trimWhitespace: "Trim Whitespace"
        case .sortLines: "Sort Lines"
        case .uniqueLines: "Remove Duplicate Lines"
        case .reverseLines: "Reverse Lines"
        case .countCharacters: "Count Characters, Words and Lines"
        }
    }

    public var keywords: [String] {
        switch self {
        case .jsonPretty: ["json", "pretty", "beautify", "indent"]
        case .jsonMinify: ["json", "compact", "compress"]
        case .base64Encode, .base64Decode: ["base64", "b64"]
        case .urlEncode, .urlDecode: ["url", "percent", "escape", "uri"]
        case .uppercase, .lowercase, .titleCase: ["case", "capitalize"]
        case .camelCase, .pascalCase, .snakeCase, .kebabCase, .constantCase: ["case", "identifier", "variable"]
        case .trimWhitespace: ["strip", "spaces"]
        case .sortLines, .uniqueLines, .reverseLines: ["lines", "dedupe"]
        case .countCharacters: ["length", "words", "stats"]
        }
    }

    public var symbolName: String {
        switch self {
        case .jsonPretty, .jsonMinify: "curlybraces"
        case .base64Encode, .base64Decode: "number"
        case .urlEncode, .urlDecode: "link"
        case .uppercase, .lowercase, .titleCase: "textformat"
        case .camelCase, .pascalCase, .snakeCase, .kebabCase, .constantCase: "textformat.abc"
        case .trimWhitespace: "scissors"
        case .sortLines, .uniqueLines, .reverseLines: "list.bullet"
        case .countCharacters: "number.square"
        }
    }

    /// Whether the result is informational (shown, not pasted over the input).
    public var isReport: Bool { self == .countCharacters }

    /// The transformed text, or `nil` when the input isn't valid for this transform.
    public func apply(_ input: String) -> String? {
        switch self {
        case .jsonPretty: Self.json(input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        case .jsonMinify: Self.json(input, options: [.withoutEscapingSlashes])
        case .base64Encode: Data(input.utf8).base64EncodedString()
        case .base64Decode: Self.base64Decode(input)
        case .urlEncode: input.addingPercentEncoding(withAllowedCharacters: Self.urlUnreserved)
        case .urlDecode: Self.urlDecode(input)
        case .uppercase: input.uppercased()
        case .lowercase: input.lowercased()
        case .titleCase: Self.mapLines(input) { Self.words(in: $0).map(Self.capitalized).joined(separator: " ") }
        case .camelCase: Self.mapLines(input) { Self.identifier($0, upperFirst: false) }
        case .pascalCase: Self.mapLines(input) { Self.identifier($0, upperFirst: true) }
        case .snakeCase: Self.mapLines(input) { Self.words(in: $0).map { $0.lowercased() }.joined(separator: "_") }
        case .kebabCase: Self.mapLines(input) { Self.words(in: $0).map { $0.lowercased() }.joined(separator: "-") }
        case .constantCase: Self.mapLines(input) { Self.words(in: $0).map { $0.uppercased() }.joined(separator: "_") }
        case .trimWhitespace: Self.mapLines(input.trimmingCharacters(in: .whitespacesAndNewlines)) { $0.trimmingCharacters(in: .whitespaces) }
        case .sortLines: Self.lines(input).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "\n")
        case .uniqueLines: Self.unique(Self.lines(input)).joined(separator: "\n")
        case .reverseLines: Self.lines(input).reversed().joined(separator: "\n")
        case .countCharacters: Self.stats(input)
        }
    }

    // MARK: - Helpers

    private static let urlUnreserved: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    private static func json(_ input: String, options: JSONSerialization.WritingOptions) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [.fragmentsAllowed]),
              let data = try? JSONSerialization.data(withJSONObject: object, options: options.union(.fragmentsAllowed))
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func base64Decode(_ input: String) -> String? {
        var text = input.filter { !$0.isWhitespace }
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard !text.isEmpty else { return nil }
        if text.count % 4 != 0 { text += String(repeating: "=", count: 4 - text.count % 4) }
        guard let data = Data(base64Encoded: text) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func urlDecode(_ input: String) -> String? {
        let decoded = input.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        return decoded == input ? nil : decoded
    }

    private static func lines(_ input: String) -> [String] {
        input.components(separatedBy: .newlines)
    }

    private static func mapLines(_ input: String, _ transform: (String) -> String) -> String {
        lines(input).map(transform).joined(separator: "\n")
    }

    private static func unique(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        return lines.filter { seen.insert($0).inserted }
    }

    private static func capitalized(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst().lowercased()
    }

    private static func identifier(_ line: String, upperFirst: Bool) -> String {
        words(in: line).enumerated().map { index, word in
            index == 0 && !upperFirst ? word.lowercased() : capitalized(word)
        }.joined()
    }

    /// Splits on non-alphanumerics and on lower→upper / acronym→word boundaries ("parseHTTPResponse" → parse, HTTP, Response).
    static func words(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { words.append(current); current = "" }
                continue
            }
            if let previous = current.last, character.isUppercase {
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                let startsWord = previous.isLowercase || previous.isNumber
                    || (previous.isUppercase && (next?.isLowercase ?? false))
                if startsWord { words.append(current); current = "" }
            }
            current.append(character)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    private static func stats(_ input: String) -> String {
        let words = input.split { $0.isWhitespace || $0.isNewline }.count
        let lines = input.isEmpty ? 0 : lines(input).count
        return "\(input.count) characters · \(words) words · \(lines) lines · \(input.utf8.count) bytes"
    }
}
