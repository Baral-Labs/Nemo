import Foundation

/// Ordered, duplicate-free list of pinned item keys.
public struct FavoritesList: Equatable, Sendable {
    public private(set) var keys: [String]

    public init(keys: [String] = []) {
        var seen = Set<String>()
        self.keys = keys.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public func contains(_ key: String) -> Bool { keys.contains(key) }

    /// Appends `key` at the end; no-op when already present.
    public mutating func add(_ key: String) {
        guard !key.isEmpty, !contains(key) else { return }
        keys.append(key)
    }

    public mutating func remove(_ key: String) {
        keys.removeAll { $0 == key }
    }

    public mutating func toggle(_ key: String) {
        contains(key) ? remove(key) : add(key)
    }

    /// Moves the keys at `offsets` so they land before the key that was at `destination` (SwiftUI `onMove` semantics).
    public mutating func move(fromOffsets offsets: [Int], toOffset destination: Int) {
        let valid = Set(offsets.filter { keys.indices.contains($0) })
        guard !valid.isEmpty else { return }
        let moving = valid.sorted().map { keys[$0] }
        let insertAt = min(max(destination, 0), keys.count) - valid.filter { $0 < destination }.count
        var remaining = keys.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        remaining.insert(contentsOf: moving, at: min(max(insertAt, 0), remaining.count))
        keys = remaining
    }

    /// Moves `key` one place up (`-1`) or down (`+1`).
    public mutating func shift(_ key: String, by delta: Int) {
        guard let index = keys.firstIndex(of: key) else { return }
        let target = min(max(index + delta, 0), keys.count - 1)
        guard target != index else { return }
        keys.swapAt(index, target)
    }

    /// The items for these keys, in favorite order; keys with no current item are skipped.
    public func resolve(in items: [SearchItem]) -> [SearchItem] {
        let byKey = Dictionary(items.map { ($0.stableKey, $0) }, uniquingKeysWith: { first, _ in first })
        return keys.compactMap { byKey[$0] }
    }
}
