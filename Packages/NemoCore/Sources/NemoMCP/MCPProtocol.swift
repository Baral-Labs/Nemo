import Foundation
import NemoAI

/// The JSON-RPC and Model Context Protocol wire types Nemo speaks.
///
/// Only the parts Nemo uses are modelled: the handshake, tool discovery and tool calls.
/// Unknown fields are ignored so a server can send more than we read.
public enum MCP {
    /// The protocol revision Nemo asks for. A server may answer with an older one.
    public static let protocolVersion = "2025-06-18"

    public static let clientName = "Nemo"

    /// A message read off a transport: either an answer to one of our requests or a server-initiated message.
    public enum Incoming: Sendable, Equatable {
        case response(id: RequestID, result: Result<JSONValue, Failure>)
        case notification(method: String, parameters: JSONValue)
        /// A request from the server. Nemo answers "method not found" rather than staying silent.
        case request(id: RequestID, method: String)

        /// Reads one JSON-RPC message, or nil when it isn't one we can act on.
        public init?(_ value: JSONValue) {
            let id = RequestID(value["id"])
            let method = value["method"]?.string
            switch (id, method) {
            case (let id?, nil):
                if let error = value["error"], error != .null {
                    self = .response(id: id, result: .failure(Failure(error)))
                } else {
                    self = .response(id: id, result: .success(value["result"] ?? .null))
                }
            case (let id?, let method?):
                self = .request(id: id, method: method)
            case (nil, let method?):
                self = .notification(method: method, parameters: value["params"] ?? .null)
            case (nil, nil):
                return nil
            }
        }
    }

    /// JSON-RPC allows either a string or a number; we send numbers and echo back whatever we're given.
    public enum RequestID: Hashable, Sendable {
        case number(Int)
        case string(String)

        init?(_ value: JSONValue?) {
            switch value {
            case .some(.string(let text)): self = .string(text)
            case .some(.number(let value)) where value.isFinite: self = .number(Int(value))
            default: return nil
            }
        }

        var json: JSONValue {
            switch self {
            case .number(let value): .number(Double(value))
            case .string(let value): .string(value)
            }
        }
    }

    /// A JSON-RPC error object, or a stand-in for a failure we detected ourselves.
    public struct Failure: LocalizedError, Sendable, Equatable {
        public var code: Int
        public var message: String

        public init(code: Int, message: String) {
            self.code = code
            self.message = message
        }

        init(_ value: JSONValue) {
            code = value["code"]?.int ?? 0
            let text = value["message"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            message = (text?.isEmpty == false ? text : nil) ?? "The server reported an error."
        }

        public var errorDescription: String? { message }
    }

    /// Builds the JSON-RPC envelope for a request.
    static func request(id: RequestID, method: String, parameters: JSONValue?) -> JSONValue {
        var object: [String: JSONValue] = ["jsonrpc": "2.0", "id": id.json, "method": .string(method)]
        if let parameters { object["params"] = parameters }
        return .object(object)
    }

    static func notification(method: String, parameters: JSONValue?) -> JSONValue {
        var object: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let parameters { object["params"] = parameters }
        return .object(object)
    }

    static func errorResponse(id: RequestID, code: Int, message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id.json,
         "error": ["code": .number(Double(code)), "message": .string(message)]]
    }
}

/// What a server told us about itself during the handshake.
public struct MCPServerInfo: Sendable, Equatable {
    public var name: String
    public var version: String?
    public var protocolVersion: String
    public var instructions: String?
    /// Whether the server said its tool list can change while connected.
    public var toolListChanges: Bool
    /// Whether the server advertised `resources` / `prompts`. Nemo only calls what was advertised.
    public var hasResources: Bool
    public var hasPrompts: Bool

    init(_ result: JSONValue) {
        let info = result["serverInfo"]
        name = info?["name"]?.string ?? "Server"
        version = info?["version"]?.string
        protocolVersion = result["protocolVersion"]?.string ?? MCP.protocolVersion
        instructions = result["instructions"]?.string
        toolListChanges = result["capabilities"]?["tools"]?["listChanged"]?.bool ?? false
        hasResources = result["capabilities"]?["resources"] != nil
        hasPrompts = result["capabilities"]?["prompts"] != nil
    }
}

/// A tool a server offers.
public struct MCPToolDescriptor: Sendable, Equatable {
    public var name: String
    public var title: String
    public var description: String
    public var inputSchema: JSONValue
    /// The server's own hint about what the tool does, used to pick a risk tier.
    public var annotations: MCPToolAnnotations

    init?(_ value: JSONValue) {
        guard let name = value["name"]?.string, !name.isEmpty else { return nil }
        self.name = name
        let given = value["title"]?.string ?? value["annotations"]?["title"]?.string
        title = (given?.isEmpty == false ? given : nil) ?? name
        description = value["description"]?.string ?? ""
        // Servers may omit the schema; the model still needs a valid object schema.
        if let schema = value["inputSchema"], schema.object != nil {
            inputSchema = schema
        } else {
            inputSchema = ["type": "object", "properties": .object([:])]
        }
        annotations = MCPToolAnnotations(value["annotations"])
    }
}

/// The optional behaviour hints from a tool's `annotations`.
///
/// They are advice from the server, not a guarantee, so Nemo only ever uses them to ask the user
/// *more* often than the default, never less.
public struct MCPToolAnnotations: Sendable, Equatable {
    public var readOnly: Bool?
    public var destructive: Bool?
    public var openWorld: Bool?

    init(_ value: JSONValue?) {
        readOnly = value?["readOnlyHint"]?.bool
        destructive = value?["destructiveHint"]?.bool
        openWorld = value?["openWorldHint"]?.bool
    }
}

/// The outcome of `tools/call`.
public struct MCPToolResult: Sendable, Equatable {
    /// The content blocks flattened to text. Non-text blocks are described rather than dropped.
    public var text: String
    /// Whether the server marked the call as failed. The text is still what the model should see.
    public var isError: Bool

    init(_ value: JSONValue) {
        isError = value["isError"]?.bool ?? false
        let blocks = value["content"]?.array ?? []
        let parts = blocks.compactMap(Self.describe)
        if parts.isEmpty, let structured = value["structuredContent"], structured != .null {
            text = structured.jsonString
        } else {
            text = parts.joined(separator: "\n")
        }
    }

    private static func describe(_ block: JSONValue) -> String? {
        switch block["type"]?.string {
        case "text":
            return block["text"]?.string
        case "image", "audio":
            // The bytes are useless to a text model, so say what was returned instead.
            let kind = block["type"]?.string ?? "file"
            return "[\(kind) returned: \(block["mimeType"]?.string ?? "unknown type")]"
        case "resource_link":
            let name = block["name"]?.string ?? block["uri"]?.string ?? "resource"
            return "[resource: \(name)]"
        case "resource":
            let resource = block["resource"]
            if let text = resource?["text"]?.string { return text }
            return "[resource: \(resource?["uri"]?.string ?? "unknown")]"
        default:
            return block["text"]?.string
        }
    }
}
