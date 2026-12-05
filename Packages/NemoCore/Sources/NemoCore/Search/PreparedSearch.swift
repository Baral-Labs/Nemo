import Foundation

/// A query normalized once per search instead of once per field.
struct PreparedQuery: Sendable {
    struct Term: Sendable {
        let normalized: String
        let normalizedCount: Int
        let compact: String
        let compactCount: Int
        /// Compact form compared against a field's camel-case initials.
        let initialsTerm: String
        let initialsCount: Int

        init(_ token: String) {
            normalized = SearchText.normalize(token)
            normalizedCount = normalized.count
            compact = SearchText.compact(token)
            compactCount = compact.count
            initialsTerm = SearchText.compact(normalized)
            initialsCount = initialsTerm.count
        }
    }

    let full: String
    let terms: [Term]

    init?(_ query: String) {
        let full = SearchText.normalize(query)
        guard !full.isEmpty else { return nil }
        self.full = full
        terms = full.split(separator: " ").map { Term(String($0)) }
    }
}

/// A search field with everything query-independent precomputed.
struct PreparedField: Sendable {
    let kind: SearchFieldKind
    let weight: Double
    let normalized: String
    let compact: String
    let compactCount: Int
    let tokens: [String]
    let initials: String

    var isSecondary: Bool { kind == .description || kind == .path || kind == .url }
    var secondaryKind: MatchKind { kind == .url ? .url : kind == .path ? .path : .description }

    init?(_ field: SearchField) {
        let normalized = SearchText.normalize(field.value)
        guard !normalized.isEmpty else { return nil }
        kind = field.kind
        weight = field.weight ?? {
            switch field.kind {
            case .label: 1
            case .alias, .nickname: 1.04
            default: 0.72
            }
        }()
        self.normalized = normalized
        compact = normalized.replacingOccurrences(of: " ", with: "")
        compactCount = compact.count
        tokens = normalized.split(separator: " ").map(String.init)
        initials = SearchRanking.camelInitials(field.value)
    }
}

/// Items with their search fields prepared once and reused across keystrokes.
public struct SearchIndex: Sendable {
    struct Entry: Sendable {
        let item: SearchItem
        let fields: [PreparedField]
        /// Where an alias field goes so field order matches `SearchEngine.fields(for:alias:)`.
        let aliasPosition: Int
    }

    public let items: [SearchItem]
    let entries: [Entry]
    private let positions: [String: Int]

    public init(_ items: [SearchItem] = []) {
        self.items = items
        positions = Dictionary(items.enumerated().map { ($1.stableKey, $0) }, uniquingKeysWith: { first, _ in first })
        entries = items.map { item in
            let labels = SearchEngine.labelFields(for: item).compactMap(PreparedField.init)
            let details = SearchEngine.detailFields(for: item).compactMap(PreparedField.init)
            return Entry(item: item, fields: labels + details, aliasPosition: labels.count)
        }
    }

    /// The first item with `stableKey`.
    public func item(withKey stableKey: String) -> SearchItem? {
        positions[stableKey].map { items[$0] }
    }
}
