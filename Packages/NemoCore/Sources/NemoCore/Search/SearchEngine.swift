import Foundation

/// Scores and orders provider items for a query.
public enum SearchEngine {
    static let aliasWeight = 1.08
    static let subtitleWeight = 0.74
    static let keywordWeight = 0.68

    public static func fields(for item: SearchItem, alias: String?) -> [SearchField] {
        var fields = labelFields(for: item)
        if let alias, !alias.isEmpty {
            fields.append(aliasField(alias))
        }
        return fields + detailFields(for: item)
    }

    static func labelFields(for item: SearchItem) -> [SearchField] {
        [.label(item.title)] + item.alternateNames.filter { $0 != item.title }.map(SearchField.label)
    }

    static func detailFields(for item: SearchItem) -> [SearchField] {
        var fields: [SearchField] = []
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            fields.append(SearchField(subtitle, kind: .description, weight: subtitleWeight))
        }
        return fields + item.keywords.map { SearchField($0, kind: .description, weight: keywordWeight) }
    }

    static func aliasField(_ alias: String) -> SearchField {
        SearchField(alias, kind: .alias, weight: aliasWeight)
    }

    /// Ranked matches for `query`. An empty query returns the most-used items.
    public static func search(
        _ query: String,
        in items: [SearchItem],
        aliases: [String: String] = [:],
        state: RankingState = RankingState(),
        now: Date = Date(),
        limit: Int = 50
    ) -> [SearchResult] {
        guard !SearchText.normalize(query).isEmpty else {
            return recents(in: items, state: state, now: now, limit: limit)
        }
        return search(query, in: SearchIndex(items), aliases: aliases, state: state, now: now, limit: limit)
    }

    /// Same as `search(_:in:)` over items whose fields were prepared ahead of time.
    public static func search(
        _ query: String,
        in index: SearchIndex,
        aliases: [String: String] = [:],
        state: RankingState = RankingState(),
        now: Date = Date(),
        limit: Int = 50
    ) -> [SearchResult] {
        guard let prepared = PreparedQuery(query) else {
            return recents(in: index.items, state: state, now: now, limit: limit)
        }

        var itemsByKey: [String: SearchItem] = [:]
        var candidates: [RankedCandidate] = []
        candidates.reserveCapacity(index.entries.count / 4)
        for entry in index.entries {
            let item = entry.item
            var fields = entry.fields
            if !aliases.isEmpty, let alias = aliases[item.stableKey], !alias.isEmpty,
               let aliasField = PreparedField(aliasField(alias)) {
                fields.insert(aliasField, at: entry.aliasPosition)
            }
            guard let match = SearchRanking.scoreFields(prepared, fields: fields) else { continue }
            let input = CandidateInput(
                id: item.stableKey,
                source: item.source,
                subtype: item.subtype,
                stableKey: item.stableKey,
                label: item.title,
                pathOrUrl: item.pathOrUrl,
                match: match,
                sourceQualityBoost: item.sourceQualityBoost
            )
            itemsByKey[item.stableKey] = item
            candidates.append(SearchRanking.scoreCandidate(input, query: query, state: state, now: now))
        }

        return SearchRanking.rank(candidates).prefix(limit).compactMap { ranked in
            itemsByKey[ranked.stableKey].map { SearchResult(item: $0, ranking: ranked) }
        }
    }

    /// Items launched before, most frecent first.
    public static func recents(in items: [SearchItem], state: RankingState, now: Date = Date(), limit: Int) -> [SearchResult] {
        items
            .compactMap { item -> (SearchItem, Double)? in
                let boost = state.frecencyBoost(for: item.stableKey, now: now)
                return boost > 0 ? (item, boost) : nil
            }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title < $1.0.title }
            .prefix(limit)
            .map { SearchResult(item: $0.0, ranking: nil) }
    }
}
