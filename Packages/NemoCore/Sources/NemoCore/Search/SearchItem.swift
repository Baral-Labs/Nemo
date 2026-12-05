import Foundation

/// What happens when a search item is activated. Platform targets interpret it.
public enum SearchTarget: Sendable, Hashable {
    case application(path: String)
    case file(path: String)
    case url(String)
    case command(id: String)
    /// Enters a search scope, optionally pre-filled with a query.
    case scope(id: String, query: String = "")
}

/// A searchable entry supplied by a provider (apps, settings panes, system commands, …).
public struct SearchItem: Sendable, Hashable, Identifiable {
    /// Stable across launches; used for ranking history and aliases.
    public var stableKey: String
    public var title: String
    public var subtitle: String?
    public var subtype: SearchSubtype
    public var source: SearchSource
    /// Extra names that should match like the title (e.g. localized app names).
    public var alternateNames: [String]
    /// Lower-weight terms that should still find the item.
    public var keywords: [String]
    public var target: SearchTarget
    public var sourceQualityBoost: Double
    /// SF Symbol shown when the target has no natural icon.
    public var symbolName: String?
    /// Short trailing text (a time, a due date) shown in place of the kind label, even beside a detail pane.
    public var accessory: String?

    public var id: String { stableKey }

    public init(
        stableKey: String,
        title: String,
        subtitle: String? = nil,
        subtype: SearchSubtype,
        source: SearchSource = .command,
        alternateNames: [String] = [],
        keywords: [String] = [],
        target: SearchTarget,
        sourceQualityBoost: Double = 0,
        symbolName: String? = nil,
        accessory: String? = nil
    ) {
        self.stableKey = stableKey
        self.title = title
        self.subtitle = subtitle
        self.subtype = subtype
        self.source = source
        self.alternateNames = alternateNames
        self.keywords = keywords
        self.target = target
        self.sourceQualityBoost = sourceQualityBoost
        self.symbolName = symbolName
        self.accessory = accessory
    }

    var pathOrUrl: String? {
        switch target {
        case .application(let path), .file(let path): path
        case .url(let url): url
        case .command, .scope: nil
        }
    }
}

public struct SearchResult: Sendable, Identifiable {
    public var item: SearchItem
    public var ranking: RankedCandidate?

    public var id: String { item.stableKey }

    public init(item: SearchItem, ranking: RankedCandidate? = nil) {
        self.item = item
        self.ranking = ranking
    }
}
