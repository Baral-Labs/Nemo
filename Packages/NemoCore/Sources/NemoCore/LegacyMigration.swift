import Foundation

/// Moves a user's data from the app's previous identity (`AppIdentity.Legacy`) to the current one.
/// Everything is copied, never moved, so the old app keeps working until it's deleted.
public enum LegacyMigration {
    /// UserDefaults key set once the migration has run, so it runs only once.
    public static let completedKey = "legacyMigrationCompleted"

    /// Data files in the support folder that store item keys (`system:<command>`).
    static let keyedFiles = ["ranking.json", "aliases.json"]

    private static let keyRenames = [
        ("system:\(AppIdentity.Legacy.urlScheme)-", "system:\(AppIdentity.urlScheme)-"),
    ]

    /// Rewrites built-in command keys that used the previous app's command prefix.
    public static func rewritingItemKeys(_ text: String) -> String {
        keyRenames.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Legacy defaults may include app-name-based window-frame and per-item hotkey keys.
    public static func renamedDefaultsKey(_ key: String) -> String {
        rewritingItemKeys(key).replacingOccurrences(of: AppIdentity.Legacy.name, with: AppIdentity.name)
    }

    /// `value` with item keys rewritten in strings, arrays and dictionaries. Other strings keep the old
    /// name, because they can be user-chosen (such as the name of a Shortcut).
    public static func rewritingItemKeys(in value: Any) -> Any {
        switch value {
        case let string as String: rewritingItemKeys(string)
        case let array as [Any]: array.map { rewritingItemKeys(in: $0) }
        case let dictionary as [String: Any]:
            Dictionary(dictionary.map { (rewritingItemKeys($0.key), rewritingItemKeys(in: $0.value)) },
                       uniquingKeysWith: { first, _ in first })
        default: value
        }
    }

    /// Legacy preferences to add to the current domain, renamed. Keys the current domain already has win.
    /// `legacyDefaults` are the old app's registered defaults whose values changed with the rename; they
    /// apply where the user never changed the setting, so it keeps working as it did.
    public static func defaultsToImport(legacy: [String: Any], existing: [String: Any],
                                        legacyDefaults: [String: Any] = [:]) -> [String: Any] {
        var result: [String: Any] = [:]
        let legacy = legacyDefaults.merging(legacy) { _, stored in stored }
        for (key, value) in legacy where key != completedKey {
            let newKey = renamedDefaultsKey(key)
            guard existing[newKey] == nil, result[newKey] == nil else { continue }
            result[newKey] = rewritingItemKeys(in: value)
        }
        return result
    }

    /// Copies the legacy support folder to `destination` when `destination` doesn't exist yet (or is an
    /// empty folder), then rewrites item keys in its data files. The copy is built next to `destination`
    /// and moved into place at the end, so a failure never leaves a partial folder behind. Returns whether
    /// anything was copied.
    @discardableResult
    public static func copySupportDirectory(from source: URL, to destination: URL,
                                            fileManager: FileManager = .default) throws -> Bool {
        let sourcePath = source.path(percentEncoded: false)
        let destinationPath = destination.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sourcePath, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        if fileManager.fileExists(atPath: destinationPath) {
            guard (try? fileManager.contentsOfDirectory(atPath: destinationPath))?.isEmpty == true else { return false }
        }
        let staging = destination.deletingLastPathComponent()
            .appending(path: destination.lastPathComponent + ".migrating", directoryHint: .isDirectory)
        try? fileManager.removeItem(at: staging)
        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: staging)
            for name in keyedFiles {
                let url = staging.appending(path: name)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let rewritten = rewritingItemKeys(text)
                if rewritten != text { try rewritten.write(to: url, atomically: true, encoding: .utf8) }
            }
            if fileManager.fileExists(atPath: destinationPath) { try fileManager.removeItem(at: destination) }
            try fileManager.moveItem(at: staging, to: destination)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
        return true
    }

    /// Copies Keychain items the current service doesn't have yet. Reading each legacy item can show a
    /// one-time Keychain prompt, since the item was created by the old app. Returns the accounts copied.
    @discardableResult
    public static func copyKeychainItems(from legacy: Keychain, to current: Keychain) -> [String] {
        legacy.accounts().filter { account in
            guard current.string(for: account) == nil, let value = legacy.string(for: account) else { return false }
            return current.set(value, for: account)
        }
    }
}
