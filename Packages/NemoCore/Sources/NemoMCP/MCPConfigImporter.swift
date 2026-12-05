import Foundation
import NemoAI

/// Reads the `{"mcpServers": {...}}` JSON that Claude Desktop, Cursor and most other MCP clients use.
public enum MCPConfigImporter {
    public struct Imported: Sendable, Equatable {
        public var server: MCPServerConfig
        /// Environment variables or headers whose values belong in the Keychain.
        public var secrets: [String: String]
    }

    public struct Skipped: Sendable, Equatable {
        public var name: String
        public var reason: String
    }

    public struct Result: Sendable, Equatable {
        public var servers: [Imported]
        public var skipped: [Skipped]
    }

    public enum ImportError: Error, LocalizedError, Equatable {
        case notJSON
        case notAnObject
        case noServers

        public var errorDescription: String? {
            switch self {
            case .notJSON: "That isn't valid JSON."
            case .notAnObject: "Expected a JSON object like {\"mcpServers\": {…}}."
            case .noServers: "No servers found. The JSON needs an \"mcpServers\" object."
            }
        }
    }

    /// Parses the text. `existingNames` are skipped rather than duplicated.
    public static func parse(_ text: String, existingNames: Set<String> = []) throws -> Result {
        guard let root = JSONValue.parse(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw ImportError.notJSON }
        guard let object = root.object else { throw ImportError.notAnObject }
        guard let entries = (object["mcpServers"] ?? object["servers"] ?? object["mcp"]?["servers"])?.object,
              !entries.isEmpty
        else { throw ImportError.noServers }

        var taken = Set(existingNames.map { $0.lowercased() })
        var result = Result(servers: [], skipped: [])
        for name in entries.keys.sorted() {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { result.skipped.append(.init(name: name, reason: "It has no name.")); continue }
            if taken.contains(trimmed.lowercased()) {
                result.skipped.append(.init(name: trimmed, reason: "A connector with this name already exists."))
                continue
            }
            switch convert(name: trimmed, entries[name]!) {
            case .success(let imported):
                taken.insert(trimmed.lowercased())
                result.servers.append(imported)
            case .failure(let reason):
                result.skipped.append(.init(name: trimmed, reason: reason.message))
            }
        }
        return result
    }

    /// Saves the servers and moves their secrets into the Keychain.
    @discardableResult
    public static func apply(_ result: Result, to store: MCPServerStore) -> [MCPServerConfig] {
        result.servers.map { imported in
            store.save(imported.server)
            for (key, value) in imported.secrets.sorted(by: { $0.key < $1.key }) {
                store.setSecret(value, for: key, server: imported.server)
            }
            return store.server(id: imported.server.id) ?? imported.server
        }
    }

    /// Whether a variable or header probably holds a credential, judging by its name and value.
    public static func looksSecret(key: String, value: String) -> Bool {
        let name = key.lowercased()
        let markers = ["token", "key", "secret", "password", "passwd", "auth", "credential", "bearer", "cookie", "signature"]
        if markers.contains(where: name.contains) { return true }
        let prefixes = ["bearer ", "basic ", "sk-", "ghp_", "gho_", "github_pat_", "xoxp-", "xoxb-", "xapp-", "ntn_", "secret_", "lin_api_"]
        let lowered = value.lowercased()
        return prefixes.contains { lowered.hasPrefix($0) }
    }

    private struct Rejection: Error { let message: String }

    private static func convert(name: String, _ value: JSONValue) -> Swift.Result<Imported, Rejection> {
        guard let entry = value.object else { return .failure(Rejection(message: "It isn't an object.")) }
        let type = entry["type"]?.string?.lowercased()
        let command = entry["command"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let url = (entry["url"] ?? entry["serverUrl"])?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let enabled = !(entry["disabled"]?.bool ?? false)

        if !url.isEmpty && (type == nil || type != "stdio") && command.isEmpty {
            if type == "sse" { return .failure(Rejection(message: "Legacy SSE servers aren't supported; use the server's streamable HTTP address.")) }
            guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  parsed.host?.isEmpty == false
            else { return .failure(Rejection(message: "The address isn't a valid web address.")) }
            var headers: [String: String] = [:]
            var secrets: [String: String] = [:]
            for (key, raw) in (entry["headers"]?.object ?? [:]) {
                let text = stringValue(raw)
                if looksSecret(key: key, value: text), !text.isEmpty { secrets[key] = text } else { headers[key] = text }
            }
            let server = MCPServerConfig(name: name, kind: .http, isEnabled: enabled, url: url, headers: headers)
            return .success(Imported(server: server, secrets: secrets))
        }

        guard !command.isEmpty else {
            return .failure(Rejection(message: "It needs either a \"command\" or a \"url\"."))
        }
        let arguments = (entry["args"]?.array ?? []).map(stringValue)
        var environment: [String: String] = [:]
        var secrets: [String: String] = [:]
        for (key, raw) in (entry["env"]?.object ?? [:]) {
            let text = stringValue(raw)
            if looksSecret(key: key, value: text), !text.isEmpty { secrets[key] = text } else { environment[key] = text }
        }
        // Pasted commands run as the user, so they start off until reviewed and switched on by hand.
        let server = MCPServerConfig(
            name: name, kind: .stdio, isEnabled: false, command: command, arguments: arguments,
            environment: environment, workingDirectory: entry["cwd"]?.string ?? "")
        return .success(Imported(server: server, secrets: secrets))
    }

    private static func stringValue(_ value: JSONValue) -> String {
        switch value {
        case .string(let text): text
        case .bool(let flag): flag ? "true" : "false"
        case .null: ""
        default: value.int.map(String.init) ?? value.jsonString
        }
    }
}
