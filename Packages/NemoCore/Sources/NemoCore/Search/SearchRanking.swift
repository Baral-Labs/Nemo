import Foundation

// Keep the numbers in sync with the golden tests in SearchRankingTests.

public enum SearchSource: String, Sendable, Codable, Hashable {
    case command
    case file
    case browser
    case openURL = "open-url"
    case directSearch = "direct-search"
}

public enum SearchSubtype: String, Sendable, Codable, Hashable, CaseIterable {
    case app
    case systemCommand = "system-command"
    case extensionCommand = "extension-command"
    case scriptCommand = "script-command"
    case quicklink
    case file
    case folder
    case contact
    case event
    case reminder
    case openTab = "open-tab"
    case bookmark
    case history
    case nickname
    case openURL = "open-url"
    case directSearch = "direct-search"

    public var tierBoost: Double {
        switch self {
        case .app: 155
        case .file: 125
        case .folder: 115
        case .contact: 110
        case .event, .reminder: 100
        case .nickname: 145
        case .quicklink: 105
        case .extensionCommand, .scriptCommand: 85
        case .systemCommand: 75
        case .openTab: 45
        case .bookmark: 35
        case .history: 0
        case .openURL: 1000
        case .directSearch: 0
        }
    }
}

public enum MatchKind: String, Sendable, Codable, Hashable {
    case exact
    case aliasExact = "alias-exact"
    case nicknameExact = "nickname-exact"
    case prefix
    case tokenPrefix = "token-prefix"
    case compactPrefix = "compact-prefix"
    case wordBoundaryFuzzy = "word-boundary-fuzzy"
    case contains
    case subsequence
    case description
    case path
    case url

    public var rank: Int {
        switch self {
        case .exact, .aliasExact, .nicknameExact: 12
        case .prefix: 11
        case .tokenPrefix: 10
        case .compactPrefix: 9
        case .wordBoundaryFuzzy: 8
        case .contains: 7
        case .subsequence: 6
        case .description: 5
        case .path, .url: 4
        }
    }

    public var isExact: Bool { self == .exact || self == .aliasExact || self == .nicknameExact }
}

public enum SearchFieldKind: String, Sendable, Codable, Hashable {
    case label, alias, nickname, description, path, url
}

public struct SearchField: Sendable, Hashable {
    public var value: String
    public var kind: SearchFieldKind
    public var weight: Double?

    public init(_ value: String, kind: SearchFieldKind, weight: Double? = nil) {
        self.value = value
        self.kind = kind
        self.weight = weight
    }

    public static func label(_ value: String) -> SearchField { .init(value, kind: .label) }
}

public struct FieldMatch: Sendable, Hashable {
    public var kind: MatchKind
    public var score: Double
}

/// Inputs for scoring one candidate. Boosts and penalties come from the provider.
public struct CandidateInput: Sendable {
    public var id: String
    public var source: SearchSource
    public var subtype: SearchSubtype
    public var stableKey: String
    public var label: String
    public var pathOrUrl: String?
    public var nickname: String?
    public var match: FieldMatch
    public var sourceQualityBoost: Double
    public var freshnessBoost: Double
    public var pathLocationBoost: Double
    public var noisePenalty: Double
    public var depthPenalty: Double

    public init(
        id: String,
        source: SearchSource,
        subtype: SearchSubtype,
        stableKey: String,
        label: String,
        pathOrUrl: String? = nil,
        nickname: String? = nil,
        match: FieldMatch,
        sourceQualityBoost: Double = 0,
        freshnessBoost: Double = 0,
        pathLocationBoost: Double = 0,
        noisePenalty: Double = 0,
        depthPenalty: Double = 0
    ) {
        self.id = id
        self.source = source
        self.subtype = subtype
        self.stableKey = stableKey
        self.label = label
        self.pathOrUrl = pathOrUrl
        self.nickname = nickname
        self.match = match
        self.sourceQualityBoost = sourceQualityBoost
        self.freshnessBoost = freshnessBoost
        self.pathLocationBoost = pathLocationBoost
        self.noisePenalty = noisePenalty
        self.depthPenalty = depthPenalty
    }
}

public struct RankedCandidate: Sendable, Identifiable {
    public var input: CandidateInput
    public var tierBoost: Double
    public var frecencyBoost: Double
    public var adaptiveInputBoost: Double
    public var finalScore: Double
    public var isProtectedIntentMatch: Bool
    public var isNicknameMatch: Bool
    public var isOrganicBrowserResult: Bool
    /// A search-results page (Google, Bing…) in browser history; computed once because comparisons are hot.
    public var isSearchEngineResult: Bool = false

    public var id: String { input.id }
    public var stableKey: String { input.stableKey }
    public var label: String { input.label }
    public var subtype: SearchSubtype { input.subtype }
    public var source: SearchSource { input.source }
    public var matchKind: MatchKind { input.match.kind }
    public var matchScore: Double { input.match.score }
}

public enum SearchRanking {
    public static let resultsLimit = 8
    public static let promotionScore: Double = 700

    // MARK: Field scoring

    public static func scoreFields(query: String, fields: [SearchField]) -> FieldMatch? {
        guard let prepared = PreparedQuery(query) else { return nil }
        return scoreFields(prepared, fields: fields.compactMap(PreparedField.init))
    }

    static func scoreFields(_ query: PreparedQuery, fields: [PreparedField]) -> FieldMatch? {
        var total = 0.0
        var bestKind = MatchKind.subsequence
        for term in query.terms {
            var bestForTerm: FieldMatch?
            for field in fields {
                guard let scored = scoreSingleField(term, fullQuery: query.full, field: field) else { continue }
                if bestForTerm == nil || scored.score > bestForTerm!.score {
                    bestForTerm = scored
                }
            }
            guard let best = bestForTerm else { return nil }
            total += best.score
            if best.kind.rank > bestKind.rank { bestKind = best.kind }
        }
        return FieldMatch(kind: bestKind, score: jsRound(total / Double(query.terms.count)))
    }

    private static func scoreSingleField(_ term: PreparedQuery.Term, fullQuery: String, field: PreparedField) -> FieldMatch? {
        let normalized = field.normalized
        let compactField = field.compact
        let normalizedTerm = term.normalized
        let compactTerm = term.compact

        var kind: MatchKind
        var base: Double

        if normalized == fullQuery || normalized == normalizedTerm {
            kind = field.kind == .alias ? .aliasExact : field.kind == .nickname ? .nicknameExact : .exact
            base = 1000
        } else if normalized.hasPrefix(normalizedTerm) {
            kind = .prefix
            base = 900
        } else if field.tokens.contains(where: { $0.hasPrefix(normalizedTerm) }) {
            kind = .tokenPrefix
            base = 780
        } else if !compactTerm.isEmpty, compactField.hasPrefix(compactTerm) {
            kind = .compactPrefix
            base = 740
        } else if !normalizedTerm.isEmpty, term.initialsCount >= 2, field.initials.hasPrefix(term.initialsTerm) {
            kind = .wordBoundaryFuzzy
            let compactness = max(0, 1 - Double(max(0, field.compactCount - term.compactCount)) / 24)
            base = 620 + jsRound(compactness * 110)
        } else if term.normalizedCount >= 2, normalized.contains(normalizedTerm) {
            kind = .contains
            base = 560
        } else if term.compactCount >= 2, isSubsequence(compactTerm, of: compactField) {
            kind = .subsequence
            let density = Double(term.compactCount) / Double(max(field.compactCount, term.compactCount))
            base = 380 + jsRound(min(140, density * 170))
        } else {
            return nil
        }

        if field.isSecondary, base < 900 {
            kind = field.secondaryKind
            base = min(500, max(260, jsRound(base * 0.72)))
        }

        let compactnessBoost: Double = (kind.isExact || kind == .prefix)
            ? Double(max(0, 36 - max(0, field.compactCount - term.compactCount) * 2))
            : 0
        return FieldMatch(kind: kind, score: jsRound((base + compactnessBoost) * field.weight))
    }

    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var needleIterator = needle.makeIterator()
        var current = needleIterator.next()
        for char in haystack {
            guard let wanted = current else { break }
            if char == wanted { current = needleIterator.next() }
        }
        return current == nil
    }

    private static let camelBoundaryRegex = try! NSRegularExpression(
        pattern: "[A-Z]?[a-z]+|[A-Z]+(?![a-z])|\\d+"
    )

    /// Compacted first characters of each camel-case/word/number run (`XMLHttpRequest` → `xhr`).
    static func camelInitials(_ raw: String) -> String {
        if let ascii = asciiCamelInitials(raw) { return SearchText.compact(ascii) }
        return SearchText.compact(regexCamelInitials(raw))
    }

    static func regexCamelInitials(_ raw: String) -> String {
        let ns = raw as NSString
        let initials = camelBoundaryRegex
            .matches(in: raw, range: NSRange(location: 0, length: ns.length))
            .compactMap { ns.substring(with: $0.range).first }
        return String(initials)
    }

    /// Hand-rolled equivalent of `camelBoundaryRegex` for ASCII input; nil when `raw` has non-ASCII bytes.
    static func asciiCamelInitials(_ raw: String) -> String? {
        let bytes = Array(raw.utf8)
        guard !bytes.contains(where: { $0 >= 0x80 }) else { return nil }
        func isUpper(_ b: UInt8) -> Bool { b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z") }
        func isLower(_ b: UInt8) -> Bool { b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z") }
        func isDigit(_ b: UInt8) -> Bool { b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") }
        var initials: [UInt8] = []
        var i = 0
        let n = bytes.count
        while i < n {
            let b = bytes[i]
            if isUpper(b), i + 1 < n, isLower(bytes[i + 1]) {
                initials.append(b)
                i += 2
                while i < n, isLower(bytes[i]) { i += 1 }
            } else if isLower(b) {
                initials.append(b)
                i += 1
                while i < n, isLower(bytes[i]) { i += 1 }
            } else if isUpper(b) {
                var end = i
                while end < n, isUpper(bytes[end]) { end += 1 }
                // `[A-Z]+(?![a-z])` backtracks one capital when the run is followed by a lowercase letter.
                if end < n, isLower(bytes[end]) { end -= 1 }
                initials.append(b)
                i = max(end, i + 1)
            } else if isDigit(b) {
                initials.append(b)
                i += 1
                while i < n, isDigit(bytes[i]) { i += 1 }
            } else {
                i += 1
            }
        }
        return String(decoding: initials, as: UTF8.self)
    }

    // MARK: Candidate scoring

    public static func scoreCandidate(
        _ input: CandidateInput,
        query: String,
        state: RankingState = RankingState(),
        now: Date = Date()
    ) -> RankedCandidate {
        let tier = input.subtype.tierBoost
        let frecency = state.frecencyBoost(for: input.stableKey, now: now)
        let adaptive = state.adaptiveInputBoost(for: input.stableKey, query: query, now: now)
        let finalScore = input.match.score + tier + input.sourceQualityBoost + frecency + adaptive
            + input.freshnessBoost + input.pathLocationBoost - input.noisePenalty - input.depthPenalty
        return RankedCandidate(
            input: input,
            tierBoost: tier,
            frecencyBoost: frecency,
            adaptiveInputBoost: adaptive,
            finalScore: finalScore,
            isProtectedIntentMatch: isProtectedIntentMatch(subtype: input.subtype, kind: input.match.kind),
            isNicknameMatch: input.subtype == .nickname || input.match.kind == .nicknameExact,
            isOrganicBrowserResult: input.source == .browser && input.subtype != .nickname,
            isSearchEngineResult: input.source == .browser && isSearchEngine(input)
        )
    }

    private static let protectedSubtypes: Set<SearchSubtype> = [.app, .file, .folder, .nickname, .quicklink]
    private static let tierOneSubtypes: Set<SearchSubtype> = [.app, .file, .folder, .nickname]
    private static let searchHosts = ["google.com", "bing.com", "duckduckgo.com"]

    public static func isProtectedIntentMatch(subtype: SearchSubtype, kind: MatchKind) -> Bool {
        protectedSubtypes.contains(subtype) && (kind.isExact || kind == .prefix)
    }

    // MARK: Ordering

    /// Negative when `a` sorts first, positive when `b` does, zero when tied.
    public static func compare(_ a: RankedCandidate, _ b: RankedCandidate) -> Double {
        // Internal results always rank above organic browser results; must be first to keep the order transitive.
        if a.isOrganicBrowserResult != b.isOrganicBrowserResult {
            return a.isOrganicBrowserResult ? 1 : -1
        }

        let browserOrder = compareOrganicBrowser(a, b)
        if browserOrder != 0 { return browserOrder }

        if a.isProtectedIntentMatch != b.isProtectedIntentMatch {
            return a.isProtectedIntentMatch ? -1 : 1
        }

        let aTierOne = a.isProtectedIntentMatch && tierOneSubtypes.contains(a.subtype)
        let bTierOne = b.isProtectedIntentMatch && tierOneSubtypes.contains(b.subtype)
        if a.subtype == .history && bTierOne { return 1 }
        if b.subtype == .history && aTierOne { return -1 }

        if a.matchKind.isExact != b.matchKind.isExact {
            return a.matchKind.isExact ? -1 : 1
        }

        let aLearned = a.adaptiveInputBoost + a.frecencyBoost
        let bLearned = b.adaptiveInputBoost + b.frecencyBoost
        let aTrust = defaultProtectedTrustRank(a)
        let bTrust = defaultProtectedTrustRank(b)
        if aTrust != bTrust && abs(aLearned - bLearned) < 90 {
            return bTrust - aTrust
        }

        if abs(a.finalScore - b.finalScore) >= 12 { return b.finalScore - a.finalScore }
        if a.tierBoost != b.tierBoost { return b.tierBoost - a.tierBoost }
        if a.adaptiveInputBoost != b.adaptiveInputBoost { return b.adaptiveInputBoost - a.adaptiveInputBoost }
        if a.frecencyBoost != b.frecencyBoost { return b.frecencyBoost - a.frecencyBoost }
        if a.label.count != b.label.count { return Double(a.label.count - b.label.count) }
        switch a.label.localizedCompare(b.label) {
        case .orderedAscending: return -1
        case .orderedDescending: return 1
        case .orderedSame: return 0
        }
    }

    private static func compareOrganicBrowser(_ a: RankedCandidate, _ b: RankedCandidate) -> Double {
        guard a.source == .browser, b.source == .browser else { return 0 }
        if a.subtype == .nickname || b.subtype == .nickname { return 0 }

        let aDestination = isDestinationBrowser(a)
        let bDestination = isDestinationBrowser(b)
        if a.isSearchEngineResult != b.isSearchEngineResult, aDestination != bDestination {
            return aDestination ? -1 : 1
        }

        let aRank = organicBrowserTrustRank(a)
        let bRank = organicBrowserTrustRank(b)
        let aLearned = a.adaptiveInputBoost + a.frecencyBoost
        let bLearned = b.adaptiveInputBoost + b.frecencyBoost
        if aRank != bRank && abs(aLearned - bLearned) < 90 {
            if aDestination != bDestination { return aDestination ? -1 : 1 }
            return bRank - aRank
        }
        return 0
    }

    private static func organicBrowserTrustRank(_ c: RankedCandidate) -> Double {
        if c.isSearchEngineResult { return 5 }
        switch c.subtype {
        case .openTab: return 30
        case .bookmark: return 24
        case .history: return 10
        default: return 0
        }
    }

    private static func isDestinationBrowser(_ c: RankedCandidate) -> Bool {
        c.matchKind == .exact || c.matchKind == .url || c.matchKind == .prefix
    }

    private static func isSearchEngine(_ c: CandidateInput) -> Bool {
        if c.subtype == .bookmark || c.subtype == .nickname { return false }
        guard let raw = c.pathOrUrl, !raw.isEmpty,
              let components = URLComponents(string: raw),
              let rawHost = components.host, components.scheme != nil else { return false }
        var host = rawHost.lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let isSearchHost = searchHosts.contains { host == $0 || host.hasSuffix(".\($0)") } || host == "search.brave.com"
        guard isSearchHost else { return false }
        let hasQuery = components.queryItems?.contains { $0.name == "q" } ?? false
        return hasQuery || components.path.contains("/search")
            || SearchText.normalize(c.label).contains("google search")
    }

    private static func defaultProtectedTrustRank(_ c: RankedCandidate) -> Double {
        guard c.isProtectedIntentMatch else { return 0 }
        switch c.subtype {
        case .app: return 50
        case .nickname: return 45
        case .quicklink: return 42
        case .file: return 35
        case .folder: return 25
        default: return 0
        }
    }

    /// Dedupe by stable key (keeping the best) and sort.
    public static func rank(_ candidates: [RankedCandidate]) -> [RankedCandidate] {
        var bestByKey: [String: RankedCandidate] = [:]
        var order: [String] = []
        for candidate in candidates {
            if let existing = bestByKey[candidate.stableKey] {
                if compare(candidate, existing) < 0 { bestByKey[candidate.stableKey] = candidate }
            } else {
                bestByKey[candidate.stableKey] = candidate
                order.append(candidate.stableKey)
            }
        }
        return order.compactMap { bestByKey[$0] }
            .enumerated()
            .sorted { lhs, rhs in
                let order = compare(lhs.element, rhs.element)
                return order != 0 ? order < 0 : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    // MARK: Completion

    public static func completionText(for c: RankedCandidate, query: String = "") -> String {
        if c.subtype == .nickname, let nickname = c.input.nickname { return nickname }
        if let raw = c.input.pathOrUrl, !raw.isEmpty, [.openTab, .bookmark, .history].contains(c.subtype) {
            if let title = browserTitleCompletion(label: c.label, query: query) { return title }
            if let host = URLComponents(string: raw)?.host, !host.isEmpty {
                return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
            return raw.replacingOccurrences(of: "^https?://", with: "", options: [.regularExpression, .caseInsensitive])
        }
        return c.label
    }

    private static func browserTitleCompletion(label: String, query: String) -> String? {
        let rawQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQuery.isEmpty, !rawLabel.isEmpty,
              let range = rawLabel.range(of: rawQuery, options: .caseInsensitive) else { return nil }
        if range.lowerBound != rawLabel.startIndex {
            let previous = rawLabel[rawLabel.index(before: range.lowerBound)]
            if previous.isASCII && (previous.isLetter || previous.isNumber) { return nil }
        }
        var end = range.upperBound
        while end < rawLabel.endIndex {
            let char = rawLabel[end]
            let allowed = char.unicodeScalars.allSatisfy { SearchText.isLetterOrNumber($0) || "'._-".unicodeScalars.contains($0) }
            guard allowed else { break }
            end = rawLabel.index(after: end)
        }
        let completion = String(rawLabel[range.lowerBound..<end])
        return completion.count > rawQuery.count ? completion : nil
    }

    public static func sharedCompletion(query: String, candidates: [RankedCandidate]) -> String? {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let last = query.last, !last.isWhitespace else { return nil }
        let lowerQuery = query.lowercased()
        let completions = candidates
            .filter {
                ($0.finalScore >= 650 && !$0.isOrganicBrowserResult)
                    || ($0.finalScore >= 720 && [.exact, .prefix, .url].contains($0.matchKind))
            }
            .map { completionText(for: $0, query: query) }
            .filter { !$0.isEmpty && $0.lowercased().hasPrefix(lowerQuery) }
        let prefix = longestCommonPrefix(completions)
        if prefix.count >= query.count + 1 { return prefix }
        if let first = completions.first, first.count >= query.count + 1 { return first }
        return nil
    }

    private static func longestCommonPrefix(_ values: [String]) -> String {
        guard var prefix = values.first.map(Array.init) else { return "" }
        for value in values.dropFirst() {
            let chars = Array(value)
            var i = 0
            while i < prefix.count, i < chars.count, prefix[i].lowercased() == chars[i].lowercased() { i += 1 }
            prefix = Array(prefix.prefix(i))
            if prefix.isEmpty { break }
        }
        return String(prefix)
    }

    /// JavaScript `Math.round` (half rounds toward +∞).
    static func jsRound(_ value: Double) -> Double { (value + 0.5).rounded(.down) }
}
