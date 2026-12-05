import Foundation
import Testing
import NemoCore
@testable import NemoAI

@Suite struct AIModelPickerTests {
    @Test func parsesModelCommand() {
        #expect(AIModelPicker.filter(in: "/model") == "")
        #expect(AIModelPicker.filter(in: "/model ") == "")
        #expect(AIModelPicker.filter(in: "/models") == "")
        #expect(AIModelPicker.filter(in: "  /MODEL  gpt 4 ") == "gpt 4")
        #expect(AIModelPicker.filter(in: "/models claude") == "claude")
    }

    @Test func ignoresOtherQueries() {
        #expect(AIModelPicker.filter(in: "what is a model") == nil)
        #expect(AIModelPicker.filter(in: "/modeling") == nil)
        #expect(AIModelPicker.filter(in: "/mod") == nil)
        #expect(AIModelPicker.filter(in: "") == nil)
    }

    @Test func filtersByEveryWord() {
        var config = AIConfiguration()
        config.add(AIProviderConfig(id: "a", kind: .openAI, models: ["gpt-4o", "gpt-4o-mini"]))
        config.add(AIProviderConfig(id: "b", kind: .anthropic, models: ["claude-sonnet"]))
        #expect(AIModelPicker.models(in: config, matching: "").count == 3)
        #expect(AIModelPicker.models(in: config, matching: "mini").map(\.modelID) == ["gpt-4o-mini"])
        #expect(AIModelPicker.models(in: config, matching: "CLAUDE anthropic").map(\.modelID) == ["claude-sonnet"])
        #expect(AIModelPicker.models(in: config, matching: "gemini").isEmpty)
    }

    @Test func rootItemOpensPickerInQuickAI() {
        #expect(AIModelPicker.rootItem.target == .scope(id: SearchScope.ai.id, query: "/model "))
        #expect(AIModelPicker.filter(in: AIModelPicker.query) == "")
    }
}
