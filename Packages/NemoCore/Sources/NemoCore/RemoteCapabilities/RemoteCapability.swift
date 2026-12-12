import Foundation

/// Backend-neutral boundary for read-only capabilities this Mac offers to a remote agent backend.
/// Hermes is the first adapter (NemoHermes.HermesRemoteCapabilityBridge); a future backend can reuse
/// `RemoteCapabilityHost` and the executors unchanged. Everything here is read-only by contract:
/// this is an allowlist of reads, not a general approval/enforcement system.
public struct RemoteCapability: Sendable, Equatable {
    public let name: String
    public let description: String
    /// JSON Schema of the arguments object, as encoded JSON.
    public let inputSchema: Data
    public init(name: String, description: String, inputSchema: Data = Data(#"{"type":"object"}"#.utf8)) {
        self.name = name; self.description = description; self.inputSchema = inputSchema
    }
}

public struct RemoteInvocation: Sendable, Equatable {
    public let id: String
    public let capability: String
    /// Encoded JSON object.
    public let arguments: Data
    public let deadline: Date
    public init(id: String, capability: String, arguments: Data, deadline: Date) {
        self.id = id; self.capability = capability; self.arguments = arguments; self.deadline = deadline
    }
}

public struct RemoteFailure: Error, Sendable, Equatable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }

    public static let optedOut = RemoteFailure("opted_out", "Remote access is turned off on this Mac")
    public static let unknownCapability = RemoteFailure("unknown_capability", "This Mac does not offer that capability")
    public static let argumentsTooLarge = RemoteFailure("payload_too_large", "Arguments are too large")
    public static let malformed = RemoteFailure("malformed", "Arguments must be a JSON object")
    public static let expired = RemoteFailure("expired", "The request deadline already passed")
    public static let busy = RemoteFailure("busy", "Too many requests are running on this Mac")
    public static let timeout = RemoteFailure("timeout", "The Mac did not finish before the deadline")
    public static let cancelled = RemoteFailure("cancelled", "The request was cancelled")
    public static let resultTooLarge = RemoteFailure("result_too_large", "The result is too large")
    public static func permissionDenied(_ what: String) -> RemoteFailure {
        RemoteFailure("permission_denied", "\(what) access is not granted to Nemo in System Settings › Privacy & Security")
    }
}

public enum RemoteResult: Sendable, Equatable {
    /// Encoded JSON value.
    case success(Data)
    case failure(RemoteFailure)
}

/// Executes allowlisted read-only capabilities. Implementations must not write and must not bypass OS permission checks.
public protocol RemoteCapabilityExecutor: Sendable {
    var capabilities: [RemoteCapability] { get }
    func execute(_ invocation: RemoteInvocation) async -> RemoteResult
}
