import Foundation
import NemoCore

/// Where connector secrets live. The app uses the Keychain; tests use memory.
public protocol MCPSecretStorage: Sendable {
    func string(for account: String) -> String?
    /// Stores `value`, or deletes the item when it is nil or empty.
    @discardableResult func set(_ value: String?, for account: String) -> Bool
}

extension Keychain: MCPSecretStorage {}

/// A secret store that never touches disk, for tests and for stores created without a Keychain.
public final class InMemorySecretStorage: MCPSecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func string(for account: String) -> String? { lock.withLock { values[account] } }

    @discardableResult
    public func set(_ value: String?, for account: String) -> Bool {
        lock.withLock { values[account] = (value?.isEmpty == false) ? value : nil }
        return true
    }
}
