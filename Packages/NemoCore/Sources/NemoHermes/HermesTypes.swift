import Foundation
import NemoCore

public enum NemoHermes {
    public static let testedHermesAgentSHA = "3b421578588243f920886e6fe79a6faa87ea026e"
}

/// A tolerant representation of server JSON. Missing keys read as `.null`.
public indirect enum HermesJSON: Codable, Hashable, Sendable {
    case object([String: HermesJSON]), array([HermesJSON]), string(String), number(Double), bool(Bool), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else if let value = try? c.decode([HermesJSON].self) { self = .array(value) }
        else { self = .object(try c.decode([String: HermesJSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .bool(let value): try c.encode(value)
        case .null: try c.encodeNil()
        }
    }

    public subscript(_ key: String) -> HermesJSON {
        if case .object(let values) = self { return values[key] ?? .null }
        return .null
    }
    public var text: String? { if case .string(let value) = self { return value }; return nil }
    public var list: [HermesJSON]? { if case .array(let value) = self { return value }; return nil }
    public var fields: [String: HermesJSON]? { if case .object(let value) = self { return value }; return nil }
    public var flag: Bool? { if case .bool(let value) = self { return value }; return nil }
    public var integer: Int? { if case .number(let value) = self { return Int(exactly: value) }; return nil }
}

public enum HermesError: Error, Equatable, Sendable {
    case invalidAddress, invalidHeader, unsupported, differentHost, wrongIdentity, signInChanged
    case browserSignInRequired, gatewayListener, outdated(String), rejected(Int), transport, stale
    /// The replay is incomplete or from a different epoch; rebuild from the snapshot.
    case replayRequiresSnapshot
}

/// A `plugin.*` JSON-RPC call refused by Hermes before the plugin ran, with Hermes' `error.data.reason`
/// (for example `permission_denied` when the account may not control the named session).
public struct HermesPluginRefusal: Error, Equatable, Sendable {
    public let code: Int
    public let reason: String
}

public struct HermesFenceRefusal: Error, Equatable, Sendable {
    public enum Reason: Equatable, Sendable { case generation, revision }
    public let reason: Reason
    public let revision: Int?
    public let generation: Int?
}

public enum HermesCompatibility {
    public static let minimumVersion = "0.21.3"

    public static func isSupported(_ version: String?) -> Bool {
        guard let reported = release(version), let minimum = release(minimumVersion) else { return true }
        return !reported.lexicographicallyPrecedes(minimum)
    }

    static func release(_ version: String?) -> [Int]? {
        guard let version else { return nil }
        let numbers = version.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
            .split(separator: ".").compactMap { Int($0) }
        return numbers.count >= 3 ? Array(numbers.prefix(3)) : nil
    }
}

/// Passwords and other long-lived secrets are stored by a caller-chosen account key.
public protocol HermesCredentialStore: Sendable {
    func string(for account: String) throws -> String?
    func set(_ value: String?, for account: String) throws
}

public struct HermesKeychainCredentialStore: HermesCredentialStore {
    private let keychain: Keychain
    public init(keychain: Keychain = Keychain()) { self.keychain = keychain }
    public func string(for account: String) throws -> String? { keychain.string(for: account) }
    public func set(_ value: String?, for account: String) throws {
        guard keychain.set(value, for: account) else { throw HermesCredentialStoreError.writeFailed }
    }
}

public enum HermesCredentialStoreError: Error, Sendable { case writeFailed }

/// Browser PKCE is intentionally not implemented in this target.
public protocol HermesBrowserAuthenticator: Sendable {
    func authenticate(server: URL) async throws -> String
}
