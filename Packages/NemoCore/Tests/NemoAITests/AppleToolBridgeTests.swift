#if canImport(FoundationModels)
import Foundation
import FoundationModels
import Testing
@testable import NemoAI

@Suite struct AppleToolBridgeTests {
    @Test func convertsJSONSchemaParameters() throws {
        guard #available(macOS 26, iOS 26, *) else { return }
        let definition = AIToolDefinition(name: "create_reminder", description: "Create a reminder.", parameters: [
            "type": "object",
            "properties": [
                "title": ["type": "string", "description": "What to remember."],
                "priority": ["type": "string", "enum": ["low", "high"]],
                "minutes": ["type": "integer"],
                "flagged": ["type": "boolean"],
                "tags": ["type": "array", "items": ["type": "string"]],
                "where": ["type": "object", "properties": ["city": ["type": "string"]]],
            ],
            "required": ["title"],
        ])
        let schema = try #require(AppleToolBridge.generationSchema(for: definition))
        let json = String(decoding: try JSONEncoder().encode(schema), as: UTF8.self)
        #expect(json.contains("title") && json.contains("priority") && json.contains("city"))
        #expect(AppleToolBridge.generationSchema(for: AIToolDefinition(name: "list", description: "")) != nil)
    }
}
#endif
