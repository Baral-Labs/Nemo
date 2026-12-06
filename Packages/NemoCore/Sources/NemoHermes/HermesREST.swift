import Foundation

/// The subset of Dashboard HTTP routes needed by the transport.
public enum HermesREST: Sendable {
    case status, dashboardPage, identity, profilesActive, ticket
    case profileTicket(String)
    case login(username: String, password: String)
    case sessionList(profile: String, offset: Int, archived: Bool = false)
    case sessionMessages(key: String, profile: String, offset: Int? = nil)
    case uploadImage(profile: String, filename: String, dataURL: String)
    case skills(profile: String), skillContent(name: String, profile: String)
    case memory, memoryWrite(section: HermesMemorySection, content: String)

    func request(base: URL) throws -> URLRequest {
        let path: String
        switch self {
        case .status: path = "api/status"
        case .dashboardPage: path = ""
        case .identity: path = "api/auth/me"
        case .profilesActive: path = "api/profiles/active"
        case .ticket: path = "api/auth/ws-ticket"
        case .profileTicket: path = "api/webapp/socket-ticket"
        case .login: path = "auth/password-login"
        case .sessionList: path = "api/sessions"
        case .sessionMessages(let key, _, _):
            guard !key.isEmpty, key.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "_-".unicodeScalars.contains($0) })
            else { throw HermesError.invalidAddress }
            path = "api/sessions/\(key)/messages"
        case .uploadImage: path = "api/chat/image-upload"
        case .skills: path = "api/skills"
        case .skillContent: path = "api/skills/content"
        case .memory: path = "api/memory"
        case .memoryWrite: path = "api/memory/write"
        }
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if case .profileTicket(let profile) = self {
            components?.queryItems = [URLQueryItem(name: "socket", value: "gateway"), URLQueryItem(name: "profile", value: profile)]
        }
        if case .sessionList(let profile, let offset, let archived) = self {
            guard !profile.isEmpty, offset >= 0 else { throw HermesError.invalidAddress }
            components?.queryItems = [
                URLQueryItem(name: "profile", value: profile), URLQueryItem(name: "order", value: "recent"),
                URLQueryItem(name: "archived", value: archived ? "only" : "exclude"),
                URLQueryItem(name: "limit", value: "100"), URLQueryItem(name: "offset", value: String(offset))
            ] + (archived ? [] : [URLQueryItem(name: "min_messages", value: "1")]) + [
                URLQueryItem(name: "exclude_sources", value: archived ? "kanban,oneshot,subagent,tool" : "cron,kanban,oneshot,subagent,tool")
            ]
        }
        if case .sessionMessages(_, let profile, let offset) = self {
            guard !profile.isEmpty, (offset ?? 0) >= 0 else { throw HermesError.invalidAddress }
            components?.queryItems = [URLQueryItem(name: "profile", value: profile)]
            if let offset {
                components?.queryItems?.append(contentsOf: [
                    URLQueryItem(name: "order", value: "latest"), URLQueryItem(name: "limit", value: "100"),
                    URLQueryItem(name: "offset", value: String(offset)), URLQueryItem(name: "include_compacted", value: "true")
                ])
            }
        }
        if case .uploadImage(let profile, _, _) = self {
            guard !profile.isEmpty else { throw HermesError.invalidAddress }
            components?.queryItems = [URLQueryItem(name: "profile", value: profile)]
        }
        if case .skills(let profile) = self {
            guard !profile.isEmpty else { throw HermesError.invalidAddress }
            components?.queryItems = [URLQueryItem(name: "profile", value: profile)]
        }
        if case .skillContent(let name, let profile) = self {
            guard !name.isEmpty, !profile.isEmpty else { throw HermesError.invalidAddress }
            components?.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "profile", value: profile)]
        }
        guard let url = components?.url else { throw HermesError.invalidAddress }
        var request = URLRequest(url: url)
        switch self {
        case .login(let username, let password):
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(HermesJSON.object([
                "provider": .string("basic"), "username": .string(username), "password": .string(password)
            ]))
        case .ticket, .profileTicket:
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
        case .uploadImage(_, let filename, let dataURL):
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(HermesJSON.object(["filename": .string(filename), "data_url": .string(dataURL)]))
        case .memoryWrite(let section, let content):
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(HermesJSON.object(["section": .string(section.rawValue), "content": .string(content)]))
        default: break
        }
        return request
    }

    enum UpgradePass { case ticket(String), pageToken(String) }

    static func gatewayUpgrade(base: URL, pass: UpgradePass) throws -> URLRequest {
        guard var parts = URLComponents(url: base.appendingPathComponent("api/ws"), resolvingAgainstBaseURL: false)
        else { throw HermesError.invalidAddress }
        parts.scheme = base.scheme?.lowercased() == "https" ? "wss" : "ws"
        if case .pageToken(let token) = pass { parts.queryItems = [URLQueryItem(name: "token", value: token)] }
        guard let url = parts.url else { throw HermesError.invalidAddress }
        var request = URLRequest(url: url)
        if case .ticket(let ticket) = pass {
            request.setValue("hermes-gateway-v1, hermes-gateway-ticket." + ticket, forHTTPHeaderField: "Sec-WebSocket-Protocol")
        }
        return request
    }

    static func pageToken(in page: Data) -> String? {
        guard let html = String(data: page, encoding: .utf8),
              let match = html.firstMatch(of: /__HERMES_SESSION_TOKEN__\s*=\s*"([^"\\]+)"/) else { return nil }
        return String(match.1)
    }

    static func withholdsPageToken(_ page: Data) -> Bool {
        guard pageToken(in: page) == nil, let html = String(data: page, encoding: .utf8) else { return false }
        return html.contains(/__HERMES_AUTH_REQUIRED__\s*=\s*false/)
    }
}

/// Server memory is never stored in Nemo's local agent memory.
public enum HermesMemorySection: String, Sendable { case memory, user }
