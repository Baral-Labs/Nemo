import Foundation
import NemoAI

/// Caps on what a server can hand the model. Everything an MCP server returns is untrusted and
/// unbounded, so every path that reaches the agent is cut down first.
enum MCPLimits {
    static let maxListItems = 500
    /// Characters of one resource's text shown to the model.
    static let maxTextCharacters = 20_000
    /// Characters of one whole tool result.
    static let maxResultCharacters = 40_000
    static let maxDescriptionCharacters = 200
    static let maxListedLines = 200

    static func truncate(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n[truncated: showing \(limit) of \(text.count) characters]"
    }

    static func oneLine(_ text: String?, limit: Int = maxDescriptionCharacters) -> String {
        let flat = (text ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}

public struct MCPResource: Sendable, Equatable {
    public var uri: String
    public var name: String
    public var description: String?
    public var mimeType: String?
    public var size: Int?

    init?(_ value: JSONValue) {
        guard let uri = value["uri"]?.string, !uri.isEmpty else { return nil }
        self.uri = uri
        name = value["title"]?.string ?? value["name"]?.string ?? uri
        description = value["description"]?.string
        mimeType = value["mimeType"]?.string
        size = value["size"]?.int
    }
}

public struct MCPResourceTemplate: Sendable, Equatable {
    public var uriTemplate: String
    public var name: String
    public var description: String?
    public var mimeType: String?

    init?(_ value: JSONValue) {
        guard let template = value["uriTemplate"]?.string, !template.isEmpty else { return nil }
        uriTemplate = template
        name = value["title"]?.string ?? value["name"]?.string ?? template
        description = value["description"]?.string
        mimeType = value["mimeType"]?.string
    }
}

/// One entry of a `resources/read` answer: text, or a base64 blob that is described, never shown.
public struct MCPResourceContent: Sendable, Equatable {
    public enum Body: Sendable, Equatable {
        case text(String)
        case binary(bytes: Int)
    }

    public var uri: String
    public var mimeType: String?
    public var body: Body

    init?(_ value: JSONValue) {
        uri = value["uri"]?.string ?? ""
        mimeType = value["mimeType"]?.string
        if let text = value["text"]?.string {
            body = .text(text)
        } else if let blob = value["blob"]?.string {
            let padding = blob.reversed().prefix(2).filter { $0 == "=" }.count
            body = .binary(bytes: max(0, blob.count * 3 / 4 - padding))
        } else {
            return nil
        }
    }

    /// What the model sees: text cut to a limit, or a one-line description of a binary blob.
    func rendered(limit: Int = MCPLimits.maxTextCharacters) -> String {
        switch body {
        case .text(let text):
            return MCPLimits.truncate(text, to: limit)
        case .binary(let bytes):
            let kind = mimeType.map { " \($0)," } ?? ""
            return "[binary data,\(kind) \(bytes) bytes: not shown]"
        }
    }
}

public struct MCPPrompt: Sendable, Equatable {
    public struct Argument: Sendable, Equatable {
        public var name: String
        public var description: String?
        public var required: Bool
    }

    public var name: String
    public var title: String
    public var description: String?
    public var arguments: [Argument]

    init?(_ value: JSONValue) {
        guard let name = value["name"]?.string, !name.isEmpty else { return nil }
        self.name = name
        title = value["title"]?.string ?? name
        description = value["description"]?.string
        arguments = (value["arguments"]?.array ?? []).compactMap { item in
            guard let name = item["name"]?.string else { return nil }
            return Argument(name: name, description: item["description"]?.string, required: item["required"]?.bool ?? false)
        }
    }
}

public struct MCPPromptResult: Sendable, Equatable {
    public struct Message: Sendable, Equatable {
        public var role: String
        public var text: String
    }

    public var description: String?
    public var messages: [Message]

    init(_ value: JSONValue) {
        description = value["description"]?.string
        messages = (value["messages"]?.array ?? []).map { message in
            Message(role: message["role"]?.string ?? "user", text: Self.render(message["content"]))
        }
    }

    private static func render(_ content: JSONValue?) -> String {
        guard let content else { return "" }
        switch content["type"]?.string {
        case "text": return content["text"]?.string ?? ""
        case "resource":
            return content["resource"].flatMap(MCPResourceContent.init)?.rendered() ?? "[resource]"
        case let kind?: return "[\(kind) content: not shown]"
        default: return content["text"]?.string ?? ""
        }
    }
}

// MARK: - The generic tools

/// The four tools Nemo adds for a server that offers resources or prompts. They are ordinary agent
/// tools (namespaced per server, untrusted output, `write` tier unless the user marks them read-only),
/// so approval and injection handling work exactly as they do for the server's own tools.
enum MCPBuiltinTools {
    static let listResources = "list_resources"
    static let readResource = "read_resource"
    static let listPrompts = "list_prompts"
    static let getPrompt = "get_prompt"

    static func descriptors(for info: MCPServerInfo) -> [MCPToolDescriptor] {
        var result: [MCPToolDescriptor] = []
        if info.hasResources {
            result.append(MCPToolDescriptor(
                name: listResources, title: "List resources",
                description: "Lists the resources (documents, files, records) this server exposes, including resource templates.",
                inputSchema: ["type": "object", "properties": .object([:])]))
            result.append(MCPToolDescriptor(
                name: readResource, title: "Read resource",
                description: "Reads one resource by its URI, as returned by the list-resources tool. Large or binary content is shortened or described, not returned in full.",
                inputSchema: ["type": "object",
                              "properties": ["uri": ["type": "string", "description": "The resource URI."]],
                              "required": ["uri"]]))
        }
        if info.hasPrompts {
            result.append(MCPToolDescriptor(
                name: listPrompts, title: "List prompts",
                description: "Lists the prompt templates this server offers, with their arguments.",
                inputSchema: ["type": "object", "properties": .object([:])]))
            result.append(MCPToolDescriptor(
                name: getPrompt, title: "Get prompt",
                description: "Expands one of the server's prompt templates with the given arguments and returns its messages.",
                inputSchema: ["type": "object",
                              "properties": [
                                  "name": ["type": "string", "description": "The prompt name."],
                                  "arguments": ["type": "object", "description": "Argument values, as strings.",
                                                "additionalProperties": ["type": "string"]],
                              ],
                              "required": ["name"]]))
        }
        return result
    }

    static func run(_ name: String, arguments: JSONValue, client: MCPClient) async throws -> MCPToolResult {
        let text: String
        switch name {
        case listResources:
            let resources = try await client.listResources()
            let templates = (try? await client.listResourceTemplates()) ?? []
            text = renderResources(resources, templates: templates)
        case readResource:
            guard let uri = arguments["uri"]?.string, !uri.isEmpty else { return failure("A resource URI is required.") }
            let contents = try await client.readResource(uri: uri)
            text = contents.isEmpty ? "The resource is empty." : renderContents(contents)
        case listPrompts:
            text = renderPrompts(try await client.listPrompts())
        case getPrompt:
            guard let prompt = arguments["name"]?.string, !prompt.isEmpty else { return failure("A prompt name is required.") }
            var values: [String: String] = [:]
            for (key, value) in arguments["arguments"]?.object ?? [:] {
                values[key] = value.string ?? value.jsonString
            }
            text = renderPrompt(try await client.getPrompt(name: prompt, arguments: values))
        default:
            return failure("Unknown tool.")
        }
        return MCPToolResult(text: MCPLimits.truncate(text, to: MCPLimits.maxResultCharacters), isError: false)
    }

    private static func failure(_ message: String) -> MCPToolResult { MCPToolResult(text: message, isError: true) }

    static func renderResources(_ resources: [MCPResource], templates: [MCPResourceTemplate]) -> String {
        guard !resources.isEmpty || !templates.isEmpty else { return "The server has no resources." }
        var lines: [String] = []
        for resource in resources.prefix(MCPLimits.maxListedLines) {
            var detail = [resource.mimeType, resource.size.map { "\($0) bytes" }].compactMap { $0 }.joined(separator: ", ")
            if !detail.isEmpty { detail = " (\(detail))" }
            let note = MCPLimits.oneLine(resource.description)
            lines.append("- \(MCPLimits.oneLine(resource.name, limit: 100)): \(resource.uri)\(detail)" + (note.isEmpty ? "" : " — \(note)"))
        }
        if resources.count > MCPLimits.maxListedLines {
            lines.append("… and \(resources.count - MCPLimits.maxListedLines) more resources not shown.")
        }
        if !templates.isEmpty {
            lines.append("")
            lines.append("Resource templates (fill in the placeholders to make a URI):")
            for template in templates.prefix(MCPLimits.maxListedLines) {
                let note = MCPLimits.oneLine(template.description)
                lines.append("- \(MCPLimits.oneLine(template.name, limit: 100)): \(template.uriTemplate)" + (note.isEmpty ? "" : " — \(note)"))
            }
        }
        return lines.joined(separator: "\n")
    }

    static func renderContents(_ contents: [MCPResourceContent]) -> String {
        // The per-item limit shrinks as items pile up so the sum stays within the result cap.
        let limit = max(1_000, min(MCPLimits.maxTextCharacters, MCPLimits.maxResultCharacters / max(1, contents.count)))
        return contents.map { content in
            let header = content.uri.isEmpty ? "" : "[\(content.uri)]\n"
            return header + content.rendered(limit: limit)
        }.joined(separator: "\n\n")
    }

    static func renderPrompts(_ prompts: [MCPPrompt]) -> String {
        guard !prompts.isEmpty else { return "The server has no prompts." }
        var lines = prompts.prefix(MCPLimits.maxListedLines).map { prompt -> String in
            let arguments = prompt.arguments.map { $0.required ? $0.name : "\($0.name)?" }.joined(separator: ", ")
            let note = MCPLimits.oneLine(prompt.description)
            return "- \(prompt.name)" + (arguments.isEmpty ? "" : "(\(arguments))") + (note.isEmpty ? "" : " — \(note)")
        }
        if prompts.count > MCPLimits.maxListedLines {
            lines.append("… and \(prompts.count - MCPLimits.maxListedLines) more prompts not shown.")
        }
        return lines.joined(separator: "\n")
    }

    static func renderPrompt(_ result: MCPPromptResult) -> String {
        guard !result.messages.isEmpty else { return "The prompt has no messages." }
        let header = result.description.map { "\(MCPLimits.oneLine($0, limit: 400))\n\n" } ?? ""
        return header + result.messages.map { "\($0.role): \(MCPLimits.truncate($0.text, to: MCPLimits.maxTextCharacters))" }
            .joined(separator: "\n\n")
    }
}

extension MCPToolDescriptor {
    init(name: String, title: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        annotations = MCPToolAnnotations(nil)
    }
}

extension MCPToolResult {
    init(text: String, isError: Bool) {
        self.text = text
        self.isError = isError
    }
}
