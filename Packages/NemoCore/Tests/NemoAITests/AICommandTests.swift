import Foundation
import Testing
import NemoCore
@testable import NemoAI

@Suite struct AICommandTests {
    @Test func commandIDRoundTrips() {
        let command = AICommand.builtIns[0]
        #expect(command.commandID == "aicommand:builtin.summarize")
        #expect(AICommand.id(fromCommandID: command.commandID) == "builtin.summarize")
        #expect(AICommand.id(fromCommandID: "aicommand:") == nil)
        #expect(AICommand.id(fromCommandID: "script:x") == nil)
    }

    @Test func searchItemUsesKeywordAndCommandTarget() {
        let item = AICommand.builtIns[0].searchItem
        #expect(item.stableKey == "aicommand:builtin.summarize")
        #expect(item.keywords.contains("summarize"))
        #expect(item.target == .command(id: "aicommand:builtin.summarize"))
    }

    @Test func missingPlaceholders() {
        let template = PromptTemplate("Translate to {argument} on {date}:\n\n{selection}")
        #expect(template.needsSelection)
        #expect(!template.needsClipboard)
        #expect(template.missing(in: PromptContext(selection: "  ", argument: "French")) == [.selection])
        #expect(template.missing(in: PromptContext(selection: "hi", argument: "French")).isEmpty)
    }

    @Test func duplicateIsEditableCopy() {
        let copy = AICommand.builtIns[1].duplicate()
        #expect(!copy.isBuiltIn)
        #expect(copy.id != AICommand.builtIns[1].id)
        #expect(copy.prompt == AICommand.builtIns[1].prompt)
    }

    @Test func runsOnThisMac() {
        #expect(AIProviderConfig(kind: .appleOnDevice).runsOnThisMac)
        #expect(AIProviderConfig(kind: .ollama).runsOnThisMac)
        #expect(AIProviderConfig(kind: .openAICompatible, baseURL: "http://127.0.0.1:8080/v1").runsOnThisMac)
        #expect(!AIProviderConfig(kind: .ollama, baseURL: "http://gpu-box.lan:11434").runsOnThisMac)
        #expect(!AIProviderConfig(kind: .openAI).runsOnThisMac)
    }

    @Test func onDeviceOnlyRefusesCloudModels() throws {
        var config = AIConfiguration()
        config.add(AIProviderConfig(id: "cloud", kind: .openAI, models: ["gpt-x"]))
        config.add(AIProviderConfig(id: "local", kind: .appleOnDevice, models: ["system"]))
        var command = AICommand(name: "Private", keyword: "p", prompt: "{selection}", onDeviceOnly: true)
        #expect(throws: AIError.self) { try config.resolveModel(for: command) }
        command.model = AIModelRef(providerID: "local", modelID: "system").storageKey
        #expect(try config.resolveModel(for: command).provider.id == "local")
        command.onDeviceOnly = false
        command.model = nil
        #expect(try config.resolveModel(for: command).provider.id == "cloud")
    }
}
