import Foundation
import NemoHermes
import Observation

/// A single Dashboard account, separate from the stateless /v1 AI providers.
@MainActor @Observable
final class HermesServerSettings {
    static let shared = HermesServerSettings()
    static let defaultsKey = "hermesServer.configuration"

    enum Authentication: String, Codable, CaseIterable {
        case password, open
    }

    struct Header: Codable, Equatable, Identifiable {
        let id: String
        var name: String
    }

    struct Configuration: Codable, Equatable {
        var dashboardURL = ""
        var authentication: Authentication = .password
        var username = ""
        var expectedInstallID = ""
        var defaultProfile = "default"
        var passwordAccount: String?
        var headers: [Header] = []
    }

    struct HeaderDraft: Identifiable, Equatable {
        let id: UUID
        var name: String
        var value: String
        init(id: UUID = UUID(), name: String = "", value: String = "") {
            self.id = id; self.name = name; self.value = value
        }
    }

    struct Draft: Equatable {
        var dashboardURL = ""
        var authentication: Authentication = .password
        var username = ""
        var password = ""
        var expectedInstallID = ""
        var defaultProfile = "default"
        var headers: [HeaderDraft] = []
    }

    private(set) var configuration: Configuration
    private let defaults: UserDefaults
    private let credentials: any HermesCredentialStore
    @ObservationIgnored private var observers: [UUID: @MainActor () -> Void] = [:]

    init(defaults: UserDefaults = .standard, credentials: any HermesCredentialStore = HermesKeychainCredentialStore()) {
        self.defaults = defaults
        self.credentials = credentials
        configuration = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(Configuration.self, from: $0) } ?? Configuration()
    }

    func draft() throws -> Draft {
        var draft = Draft()
        draft.dashboardURL = configuration.dashboardURL
        draft.authentication = configuration.authentication
        draft.username = configuration.username
        draft.password = try configuration.passwordAccount.flatMap { try credentials.string(for: $0) } ?? ""
        draft.expectedInstallID = configuration.expectedInstallID
        draft.defaultProfile = configuration.defaultProfile
        draft.headers = try configuration.headers.map {
            HeaderDraft(name: $0.name, value: try credentials.string(for: $0.id) ?? "")
        }
        return draft
    }

    /// Validate first, then write new Keychain slots before replacing the non-secret record.
    /// Old credentials cannot be accidentally reused by a different URL or username.
    func save(_ draft: Draft) throws {
        let address = draft.dashboardURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address) else { throw HermesError.invalidAddress }
        let profile = draft.defaultProfile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !profile.isEmpty else { throw HermesError.invalidAddress }
        let headerDrafts = draft.headers.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.value.isEmpty }
        let headers = headerDrafts.map { HermesHeader(name: $0.name, value: $0.value) }
        guard headerDrafts.allSatisfy({ !$0.value.isEmpty }) else { throw HermesError.invalidHeader }
        let probe = try HermesConnection(address: url, authentication: .open, headers: headers, credentialStore: credentials)
        probe.retire()

        var config = Configuration()
        config.dashboardURL = address
        config.authentication = draft.authentication
        config.username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        config.expectedInstallID = draft.expectedInstallID.trimmingCharacters(in: .whitespacesAndNewlines)
        config.defaultProfile = profile
        if draft.authentication == .password, !draft.password.isEmpty { config.passwordAccount = Self.account("password") }
        config.headers = headerDrafts.map { Header(id: Self.account("header"), name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let data = try JSONEncoder().encode(config)
        var written: [String] = []
        do {
            if let account = config.passwordAccount {
                try credentials.set(draft.password, for: account)
                written.append(account)
            }
            for (header, value) in zip(config.headers, headerDrafts) {
                try credentials.set(value.value, for: header.id)
                written.append(header.id)
            }
        } catch {
            for account in written { try? credentials.set(nil, for: account) }
            throw error
        }
        let old = configuration
        defaults.set(data, forKey: Self.defaultsKey)
        configuration = config
        for observer in Array(observers.values) { observer() }
        for account in old.headers.map(\.id) + [old.passwordAccount].compactMap({ $0 }) {
            try? credentials.set(nil, for: account)
        }
    }

    func makeConnection() throws -> HermesConnection {
        guard let url = URL(string: configuration.dashboardURL) else { throw HermesError.invalidAddress }
        let auth: HermesAuthentication
        switch configuration.authentication {
        case .password:
            guard let account = configuration.passwordAccount else { throw HermesError.signInChanged }
            auth = .password(username: configuration.username, password: nil, credentialKey: account)
        case .open: auth = .open
        }
        let headers = try configuration.headers.map { header in
            guard let value = try credentials.string(for: header.id), !value.isEmpty else { throw HermesError.invalidHeader }
            return HermesHeader(name: header.name, value: value)
        }
        let expected = configuration.expectedInstallID.isEmpty ? nil : configuration.expectedInstallID
        return try HermesConnection(address: url, authentication: auth, expectedInstallID: expected,
                                    headers: headers, credentialStore: credentials)
    }

    /// Probe the Dashboard and its shared socket without leaving a connection alive.
    func testConnection(using supplied: HermesConnection? = nil) async throws -> Int {
        let connection = try supplied ?? makeConnection()
        let profile = configuration.defaultProfile
        defer { connection.retire() }
        try await connection.signIn()
        let gateway = connection.gateway()
        try await gateway.connect()
        let reply = try await gateway.call(.sessionList(profile: profile))
        guard let sessions = reply["sessions"].list else { throw HermesError.unsupported }
        return sessions.count
    }

    private static func account(_ kind: String) -> String { "hermes.server.\(kind).\(UUID().uuidString)" }

    func observeChanges(_ observer: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID(); observers[id] = observer; return id
    }

    func removeObserver(_ id: UUID) { observers[id] = nil }
}
