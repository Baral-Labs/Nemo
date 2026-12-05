import Foundation
#if canImport(FoundationModels)
import FoundationModels

/// Offers Nemo's tools to Apple's on-device model. The model calls them inside its own turn, like
/// GitHub Copilot does, so each call is handed to the agent loop as a ``HostedToolCall`` and its result
/// returned to the model.
@available(macOS 26, iOS 26, *)
enum AppleToolBridge {
    /// Tools for `definitions`; each call is yielded to `output` and awaited.
    static func tools(for definitions: [AIToolDefinition],
                      output: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) -> [any Tool] {
        definitions.compactMap { definition -> (any Tool)? in
            guard let parameters = generationSchema(for: definition) else { return nil }
            return BridgedTool(name: definition.name, description: definition.description,
                               parameters: parameters) { arguments in
                await withCheckedContinuation { (resume: CheckedContinuation<String, Never>) in
                    let call = AIToolCall(id: "", name: definition.name, arguments: arguments)
                    // HostedToolCall replies exactly once, including when it's dropped unanswered.
                    let hosted = HostedToolCall(call: call) { result, _ in resume.resume(returning: result) }
                    output.yield(.hostedToolCall(hosted))
                }
            }
        }
    }

    /// The tool's JSON Schema parameters as a FoundationModels schema, if they can be converted.
    static func generationSchema(for definition: AIToolDefinition) -> GenerationSchema? {
        var namer = SchemaNamer(prefix: definition.name)
        var parameters = definition.parameters
        if parameters["type"]?.string != "object" { parameters = ["type": "object", "properties": [:]] }
        let root = schema(for: parameters, name: namer.next(), namer: &namer)
        return try? GenerationSchema(root: root, dependencies: [])
    }

    private static func schema(for json: JSONValue, name: String, namer: inout SchemaNamer) -> DynamicGenerationSchema {
        let description = json["description"]?.string
        switch json["type"]?.string {
        case "object":
            let required = Set((json["required"]?.array ?? []).compactMap(\.string))
            let properties = (json["properties"]?.object ?? [:]).sorted { $0.key < $1.key }
            var converted: [DynamicGenerationSchema.Property] = []
            for (key, value) in properties {
                let child = schema(for: value, name: namer.next(), namer: &namer)
                converted.append(.init(name: key, description: value["description"]?.string, schema: child,
                                       isOptional: !required.contains(key)))
            }
            return DynamicGenerationSchema(name: name, description: description, properties: converted)
        case "array":
            let items = schema(for: json["items"] ?? ["type": "string"], name: namer.next(), namer: &namer)
            return DynamicGenerationSchema(arrayOf: items)
        case "integer":
            return DynamicGenerationSchema(type: Int.self)
        case "number":
            return DynamicGenerationSchema(type: Double.self)
        case "boolean":
            return DynamicGenerationSchema(type: Bool.self)
        default:
            let choices = (json["enum"]?.array ?? []).compactMap(\.string)
            if !choices.isEmpty { return DynamicGenerationSchema(name: name, description: description, anyOf: choices) }
            return DynamicGenerationSchema(type: String.self)
        }
    }

    /// Unique names for the named schemas inside one tool's parameters.
    private struct SchemaNamer {
        let prefix: String
        var count = 0
        mutating func next() -> String {
            defer { count += 1 }
            return count == 0 ? "\(prefix)_arguments" : "\(prefix)_\(count)"
        }
    }
}

@available(macOS 26, iOS 26, *)
private struct BridgedTool: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema
    let handler: @Sendable (_ arguments: String) async -> String

    func call(arguments: GeneratedContent) async throws -> String {
        await handler(arguments.jsonString)
    }
}
#endif
