import Foundation
import NemoAgent
import NemoAI

/// One tool from an MCP server, presented to the model as a normal Nemo tool.
///
/// Everything an MCP server says is third-party text: tool names, descriptions and results all come
/// from code Nemo doesn't control. So the name is namespaced per server, the risk tier defaults to
/// the cautious end, and results are always treated as untrusted.
public struct MCPAgentTool: AgentTool {
    public let name: String
    public let title: String
    public let description: String
    public let parameters: JSONValue
    public let risk: ToolRisk
    /// A server's output is remote text, so it can always carry an injection attempt.
    public var untrustedOutput: Bool { true }

    /// The server-side name, which is what `tools/call` takes.
    public let remoteName: String
    public let serverID: UUID
    public let serverName: String

    private let call: @Sendable (String, JSONValue) async throws -> MCPToolResult

    public init(descriptor: MCPToolDescriptor, server: MCPServerConfig,
                call: @escaping @Sendable (String, JSONValue) async throws -> MCPToolResult) {
        remoteName = descriptor.name
        serverID = server.id
        serverName = server.name
        name = Self.toolName(descriptor.name, prefix: server.toolPrefix)
        title = "\(server.name): \(descriptor.title)"
        description = Self.describe(descriptor, server: server)
        parameters = descriptor.inputSchema
        risk = Self.risk(for: descriptor, server: server)
        self.call = call
    }

    public func run(_ arguments: JSONValue) async throws -> String {
        let result = try await call(remoteName, arguments)
        let text = result.text.isEmpty ? (result.isError ? "The tool failed." : "Done.") : result.text
        if result.isError { throw ToolError(text) }
        return text
    }

    /// A stable `snake_case` name scoped to its server. Providers reject anything else.
    static func toolName(_ remote: String, prefix: String) -> String {
        let cleaned = remote.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let slug = String(cleaned).split(separator: "_", omittingEmptySubsequences: true).joined(separator: "_")
        // Servers like Notion already start their tool names with their own name.
        let name = slug.hasPrefix(prefix + "_") ? slug : "\(prefix)_\(slug.isEmpty ? "tool" : slug)"
        // Most providers cap tool names at 64 characters.
        return name.count > 64 ? String(name.prefix(64)) : name
    }

    private static func describe(_ descriptor: MCPToolDescriptor, server: MCPServerConfig) -> String {
        let text = descriptor.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = text.isEmpty ? descriptor.title : text
        return """
            \(body)

            Provided by the “\(server.name)” connector. Use it only when the request is about \
            \(server.name) itself, never as a substitute for this Mac's own apps.
            """
    }

    /// Picks a risk tier from the server's hints, erring towards asking the user.
    ///
    /// A server could claim everything is read-only, so `readOnlyHint` alone isn't enough to skip
    /// the prompt: the user has to have marked the tool read-only themselves. Without that, the
    /// mildest tier any MCP tool gets is `write`, which asks once and can then be always-allowed.
    static func risk(for descriptor: MCPToolDescriptor, server: MCPServerConfig) -> ToolRisk {
        if descriptor.annotations.destructive == true { return .destructive }
        if server.readOnlyTools.contains(descriptor.name) { return .read }
        return .write
    }
}
