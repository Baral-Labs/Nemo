import Foundation

/// Per-server opt-in for remote capabilities. Default OFF for every server: consent given to one
/// Hermes host never applies to another (different URL, or a different expected install id).
public struct RemoteCapabilityConsent {
    public static let storeKey = "hermes.remoteCapabilities.consentedServers"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Stable identity of a configured server: scheme+host+port+path (lowercased host), plus expected install id.
    public static func serverKey(url: String, installID: String) -> String? {
        guard let c = URLComponents(string: url.trimmingCharacters(in: .whitespaces)),
              let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased(), !host.isEmpty else { return nil }
        let port = c.port.map { ":\($0)" } ?? ""
        var path = c.path; while path.hasSuffix("/") { path.removeLast() }
        return "\(scheme)://\(host)\(port)\(path)#\(installID.trimmingCharacters(in: .whitespaces))"
    }

    public func isEnabled(for key: String?) -> Bool {
        guard let key else { return false }
        return (defaults.stringArray(forKey: Self.storeKey) ?? []).contains(key)
    }

    public func set(_ enabled: Bool, for key: String?) {
        guard let key else { return }
        var keys = Set(defaults.stringArray(forKey: Self.storeKey) ?? [])
        if enabled { keys.insert(key) } else { keys.remove(key) }
        defaults.set(keys.sorted(), forKey: Self.storeKey)
    }
}

/// User-visible readiness of the remote capability registration.
public enum RemoteCapabilityStatus: Equatable, Sendable {
    case off, waitingForConnection, registering, ready, failed(String)

    public var label: String {
        switch self {
        case .off: "Off"
        case .waitingForConnection: "Waiting for Hermes connection"
        case .registering: "Connecting to Hermes…"
        case .ready: "Ready — Hermes can read upcoming events"
        case .failed(let code): Self.message(code)
        }
    }

    static func message(_ code: String) -> String {
        switch code {
        case "method_not_found", "unknown_method", "plugin_rpc_failed": "Unavailable: the nemo_remote plugin isn't enabled on this server"
        case "permission_denied": "Unavailable: this account can't control the session"
        case "too_many_devices": "Unavailable: too many devices already connected to this session"
        case "lease": "Lost: Hermes stopped renewing the registration"
        case "transport": "Unavailable: couldn't reach Hermes"
        default: "Unavailable (\(code))"
        }
    }
}
