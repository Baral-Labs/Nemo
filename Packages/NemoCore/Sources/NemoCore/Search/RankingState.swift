import Foundation

/// Learned launch history used for frecency and adaptive-input boosts.
public struct RankingState: Codable, Sendable, Equatable {
    public struct InputHistory: Codable, Sendable, Equatable {
        public var useCount: Int
        public var lastUsedAt: Date
        public var score: Double
    }

    public struct Entry: Codable, Sendable, Equatable {
        public var useCount: Int
        public var lastUsedAt: Date
        public var frecencyScore: Double
        public var inputHistory: [String: InputHistory]
    }

    public var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    static let day: TimeInterval = 86_400

    private static func ageDays(since date: Date, now: Date) -> Double {
        max(0, now.timeIntervalSince(date) / day)
    }

    // MARK: Boosts

    public func frecencyBoost(for stableKey: String, now: Date) -> Double {
        guard let entry = entries[stableKey] else { return 0 }
        let decayed = max(0, entry.frecencyScore) * pow(0.5, Self.ageDays(since: entry.lastUsedAt, now: now) / 30)
        return min(180, 70 * log1p(decayed))
    }

    public func adaptiveInputBoost(for stableKey: String, query: String, now: Date) -> Double {
        let currentKey = SearchText.inputHistoryKey(query)
        guard let history = entries[stableKey]?.inputHistory, !currentKey.isEmpty else { return 0 }
        var best = 0.0
        for (key, input) in history where !key.isEmpty && (key.hasPrefix(currentKey) || currentKey.hasPrefix(key)) {
            let decayed = max(0, input.score) * pow(0.5, Self.ageDays(since: input.lastUsedAt, now: now) / 14)
            best = max(best, min(260, 95 * decayed))
        }
        return best
    }

    // MARK: Mutation

    public mutating func recordLaunch(stableKey: String, query: String, now: Date = Date()) {
        let key = stableKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var entry = entries[key] ?? Entry(useCount: 0, lastUsedAt: now, frecencyScore: 0, inputHistory: [:])
        let decayed = max(0, entry.frecencyScore) * pow(0.5, Self.ageDays(since: entry.lastUsedAt, now: now) / 30)

        let inputKey = SearchText.inputHistoryKey(query)
        if !inputKey.isEmpty {
            let previous = entry.inputHistory[inputKey] ?? InputHistory(useCount: 0, lastUsedAt: now, score: 0)
            entry.inputHistory[inputKey] = InputHistory(
                useCount: previous.useCount + 1,
                lastUsedAt: now,
                score: max(0, previous.score) * pow(0.5, Self.ageDays(since: previous.lastUsedAt, now: now) / 14) + 1
            )
        }

        entry.useCount += 1
        entry.lastUsedAt = now
        entry.frecencyScore = decayed + 1
        entries[key] = entry
        prune(now: now)
    }

    /// Drops entries unused for 120+ days whose decayed frecency is negligible.
    /// Stored scores are not rewritten here: they are decayed
    /// relative to `lastUsedAt` when read, so rewriting would decay them twice.
    public mutating func prune(now: Date = Date()) {
        entries = entries.filter { _, entry in
            let age = Self.ageDays(since: entry.lastUsedAt, now: now)
            let frecency = max(0, entry.frecencyScore) * pow(0.5, age / 30)
            return !(age > 120 && frecency < 0.05)
        }
    }

    public mutating func reset(stableKey: String) {
        entries[stableKey] = nil
    }

    // MARK: Persistence

    public static func load(from url: URL) -> RankingState {
        guard let data = try? Data(contentsOf: url) else { return RankingState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return (try? decoder.decode(RankingState.self, from: data)) ?? RankingState()
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
