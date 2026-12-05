import Foundation
import Testing
@testable import NemoAI

@Suite struct AIIntentSupportTests {
    private var configuration: AIConfiguration {
        var config = AIConfiguration()
        config.commands = [AICommand(id: "custom.1", name: "Make Pirate", keyword: "pirate", prompt: "Talk like a pirate: {selection}")]
        config.disabledBuiltIns = ["builtin.shorter"]
        return config
    }

    @Test func findsCommandsByID() {
        #expect(AIIntentSupport.command(withID: "builtin.summarize", in: configuration)?.name == "Summarize")
        #expect(AIIntentSupport.command(withID: "custom.1", in: configuration)?.keyword == "pirate")
        #expect(AIIntentSupport.command(withID: "builtin.shorter", in: configuration) == nil, "disabled built-ins are hidden")
        #expect(AIIntentSupport.command(withID: "nope", in: configuration) == nil)
    }

    @Test func findsCommandsByTitleOrKeyword() {
        #expect(AIIntentSupport.command(named: "  make   PIRATE ", in: configuration)?.id == "custom.1")
        #expect(AIIntentSupport.command(named: "pirate", in: configuration)?.id == "custom.1")
        #expect(AIIntentSupport.command(named: "summarize", in: configuration)?.id == "builtin.summarize")
        #expect(AIIntentSupport.command(named: "  ", in: configuration) == nil)
        #expect(AIIntentSupport.command(named: "unknown", in: configuration) == nil)
    }

    @Test func searchFiltersAndRanksPrefixMatchesFirst() {
        let all = AIIntentSupport.commands(matching: "", in: configuration)
        #expect(all == configuration.allCommands)
        let found = AIIntentSupport.commands(matching: "sim", in: configuration)
        #expect(found.map(\.id).contains("builtin.explain-simply"))
        #expect(AIIntentSupport.commands(matching: "zzzz", in: configuration).isEmpty)
        let ranked = AIIntentSupport.commands(matching: "e", in: configuration).map(\.name)
        let firstNonPrefix = ranked.firstIndex { !$0.lowercased().hasPrefix("e") } ?? ranked.count
        #expect(ranked[..<firstNonPrefix].allSatisfy { $0.lowercased().hasPrefix("e") })
    }

    @Test func selectionCommandUsesInputText() throws {
        let command = AIIntentSupport.command(withID: "builtin.summarize", in: configuration)!
        let prompt = try AIIntentSupport.prompt(for: command, text: "  Long text  ")
        #expect(prompt.contains("Long text"))
        #expect(!prompt.contains("{selection}"))
    }

    @Test func argumentOnlyCommandUsesInputAsArgument() throws {
        let command = AIIntentSupport.command(withID: "builtin.define", in: configuration)!
        #expect(try AIIntentSupport.prompt(for: command, text: "ephemeral").contains("ephemeral"))
    }

    @Test func translateNeedsAnOption() throws {
        let command = AIIntentSupport.command(withID: "builtin.translate", in: configuration)!
        #expect(throws: AIIntentError.needsOption(command: command.name)) {
            try AIIntentSupport.prompt(for: command, text: "hello")
        }
        let prompt = try AIIntentSupport.prompt(for: command, text: "hello", option: "French")
        #expect(prompt.contains("French") && prompt.contains("hello"))
    }

    @Test func blankInputIsRejected() {
        let command = AIIntentSupport.command(withID: "builtin.summarize", in: configuration)!
        #expect(throws: AIIntentError.needsInput(command: command.name)) {
            try AIIntentSupport.prompt(for: command, text: "   ")
        }
    }

    @Test func clipboardCommandsReceiveTheText() throws {
        let command = AICommand(name: "Clip", keyword: "clip", prompt: "Fix: {clipboard}")
        #expect(try AIIntentSupport.prompt(for: command, text: "abc") == "Fix: abc")
    }

    @Test func browserTabCommandsAreRefused() {
        let command = AICommand(name: "Tab", keyword: "tab", prompt: "Summarize {browser-tab}")
        #expect(throws: AIIntentError.unsupportedContext(command: "Tab", source: "the frontmost browser tab")) {
            try AIIntentSupport.prompt(for: command, text: "x")
        }
    }

    @Test func questionsAndAnswersAreTrimmed() throws {
        #expect(try AIIntentSupport.question("  hi \n") == "hi")
        #expect(throws: AIIntentError.emptyPrompt) { try AIIntentSupport.question(" \n") }
        #expect(try AIIntentSupport.answer("\n 42 ") == "42")
        #expect(throws: AIIntentError.emptyAnswer) { try AIIntentSupport.answer("  ") }
    }

    @Test func errorMessagesAreReadable() {
        #expect(AIIntentError.noModelConfigured.errorDescription?.contains("Settings") == true)
        #expect(AIIntentError.commandNotFound("X").errorDescription?.contains("“X”") == true)
        #expect(AIIntentError.message(for: AIError.invalidConfiguration("Boom")) == "Boom")
        #expect(AIIntentError.message(for: AIIntentError.emptyAnswer) == "The model returned no answer.")
    }
}
