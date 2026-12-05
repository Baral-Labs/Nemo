import Foundation

/// User-defined aliases keyed by item stable key, e.g. `"app:/Applications/Safari.app": "sf"`.
public struct AliasStore: Codable, Sendable, Equatable {
    public private(set) var aliases: [String: String]

    public init(aliases: [String: String] = [:]) {
        self.aliases = aliases
    }

    public subscript(stableKey: String) -> String? {
        get { aliases[stableKey] }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            aliases[stableKey] = trimmed.isEmpty ? nil : trimmed
        }
    }

    public static func load(from url: URL) -> AliasStore {
        guard let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(AliasStore.self, from: data) else { return AliasStore() }
        return store
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
