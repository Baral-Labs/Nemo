import Foundation
import NemoAI

/// How much a tool can change. It decides when the user is asked first.
public enum ToolRisk: String, Codable, Sendable, CaseIterable {
    /// Only reads; never asks.
    case read
    /// Changes something recoverable; asks unless the user chose "Always Allow".
    case write
    /// Can lose data or run arbitrary code; always asks.
    case destructive
}

/// Something the model can call while answering.
public protocol AgentTool: Sendable {
    /// Identifier sent to the model (`snake_case`).
    var name: String { get }
    /// Short label for the transcript and approval prompts, e.g. "Search Files".
    var title: String { get }
    /// What the tool does, for the model.
    var description: String { get }
    /// JSON Schema of the arguments object.
    var parameters: JSONValue { get }
    var risk: ToolRisk { get }
    /// Whether results can carry text written by someone else (files, clipboard, web pages).
    /// After such output enters a conversation, write tools ask again even if always allowed.
    var untrustedOutput: Bool { get }
    /// One line describing this call, for approval prompts and the transcript.
    func summary(for arguments: JSONValue) -> String
    /// Runs the tool. The returned text goes back to the model; thrown errors are reported to it too.
    func run(_ arguments: JSONValue) async throws -> String
}

extension AgentTool {
    public var untrustedOutput: Bool { false }
    public var parameters: JSONValue { ["type": "object", "properties": [:]] }

    public func summary(for arguments: JSONValue) -> String {
        guard let object = arguments.object, !object.isEmpty else { return title }
        let details = object.keys.sorted().compactMap { key -> String? in
            guard let value = object[key] else { return nil }
            let text = value.string ?? value.jsonString
            // Approval prompts and the transcript get one line, so long arguments are cut.
            return "\(key): \(text.count > 120 ? String(text.prefix(120)) + "…" : text)"
        }
        let line = "\(title) — \(details.joined(separator: ", "))"
        return line.count > 300 ? String(line.prefix(300)) + "…" : line
    }

    public var definition: AIToolDefinition {
        AIToolDefinition(name: name, description: description, parameters: parameters)
    }
}

/// A tool failure whose message is safe to show the model and the user.
public struct ToolError: LocalizedError, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension JSONValue {
    /// A required string argument, trimmed.
    public func requiredString(_ key: String) throws -> String {
        guard let value = self[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            throw ToolError("Missing required argument “\(key)”.")
        }
        return value
    }

    public func optionalString(_ key: String) -> String? {
        guard let value = self[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// The tools offered to the model, looked up by name.
public struct ToolRegistry: Sendable {
    public let tools: [any AgentTool]
    private let byName: [String: any AgentTool]

    public init(_ tools: [any AgentTool]) {
        self.tools = tools
        byName = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public var definitions: [AIToolDefinition] { tools.map(\.definition) }
    public subscript(name: String) -> (any AgentTool)? { byName[name] }
    public var isEmpty: Bool { tools.isEmpty }

    /// This registry without the named tools.
    public func excluding(_ names: Set<String>) -> ToolRegistry {
        ToolRegistry(tools.filter { !names.contains($0.name) })
    }

    /// This registry with only the named tools.
    public func only(_ names: Set<String>) -> ToolRegistry {
        ToolRegistry(tools.filter { names.contains($0.name) })
    }

    /// The tool a model meant. Small models often get names slightly wrong: different case or
    /// separators (`Notion-Search`), or a connector prefix left off (`notion_search` for
    /// `notion_notion_search`). Only an unambiguous match is returned.
    public func resolve(_ requested: String) -> (any AgentTool)? {
        if let tool = byName[requested] { return tool }
        let key = Self.normalize(requested)
        guard !key.isEmpty else { return nil }
        let normalized = tools.filter { Self.normalize($0.name) == key }
        if normalized.count == 1 { return normalized[0] }
        // A single word is too vague to guess from, so a missing prefix needs at least two words.
        guard normalized.isEmpty, key.contains("_") else { return nil }
        let prefixed = tools.filter { Self.normalize($0.name).hasSuffix("_" + key) }
        return prefixed.count == 1 ? prefixed[0] : nil
    }

    /// Tool names that share words with `requested`, best match first, to help a model that guessed.
    public func suggestions(for requested: String, limit: Int = 6) -> [String] {
        let wanted = Self.words(requested)
        guard !wanted.isEmpty else { return [] }
        var scored: [(name: String, score: Int)] = []
        for tool in tools {
            let score = Self.words(tool.name).intersection(wanted).count
            if score > 0 { scored.append((tool.name, score)) }
        }
        scored.sort(by: Self.ranksBefore)
        return scored.prefix(limit).map { $0.name }
    }

    private static func ranksBefore(_ a: (name: String, score: Int), _ b: (name: String, score: Int)) -> Bool {
        if a.score != b.score { return a.score > b.score }
        if a.name.count != b.name.count { return a.name.count < b.name.count }
        return a.name < b.name
    }

    static func normalize(_ name: String) -> String {
        let mapped = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return String(mapped).split(separator: "_").joined(separator: "_")
    }

    /// Words in a name, singularised so "meeting" matches "meetings".
    private static func words(_ name: String) -> Set<String> {
        Set(normalize(name).split(separator: "_").map { word in
            word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : String(word)
        })
    }
}
