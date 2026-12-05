import Foundation
import NemoAI
import Testing
@testable import NemoAgent

@Suite struct MemoryCommandTests {
    @Test(arguments: [
        ("Remember that I'm vegetarian", "I'm vegetarian"),
        ("remember: my partner is Sam.", "My partner is Sam"),
        ("Hey Nemo, please remember I prefer metric units", "I prefer metric units"),
        ("Can you remember that my flight is BA117", "My flight is BA117"),
        ("keep in mind that I work 9 to 5", "I work 9 to 5"),
        ("save to memory: I use Neovim", "I use Neovim"),
        ("Add I live in Pune to your memory", "I live in Pune"),
    ])
    func remembers(_ message: String, _ fact: String) {
        #expect(MemoryCommand.parse(message) == .remember(fact))
    }

    @Test(arguments: [
        ("Forget that I'm vegetarian", "I'm vegetarian"),
        ("forget about my old address", "my old address"),
        ("Please remove my partner's name from memory", "my partner's name"),
        ("delete the memory about Neovim", "Neovim"),
    ])
    func forgets(_ message: String, _ target: String) {
        #expect(MemoryCommand.parse(message) == .forget(target))
    }

    @Test(arguments: [
        "What do you know about me?", "what do you remember about me", "Show my memories",
        "list memories", "What's in your memory?", "who am i?", "What have you saved about me?",
    ])
    func lists(_ message: String) {
        #expect(MemoryCommand.parse(message) == .list)
    }

    @Test(arguments: [
        "Remember to buy milk", "Do you remember what I said?", "remember when we talked about Rust",
        "forget it", "Forget everything", "Remember this", "What is memory safety?",
        "How do I remember names better?", "I can't remember the command for tar", "forget to commit",
        "Remember that\nI like tea", "remember me", "Write a poem about memory",
        "Forget that, tell me about Paris", "forget it; what's the weather",
    ])
    func ignoresOrdinaryMessages(_ message: String) {
        #expect(MemoryCommand.parse(message) == nil)
    }

    @Test func performsAgainstTheStore() {
        let store = MemoryStore(url: nil)
        #expect(!MemoryCommand.remember("I'm vegetarian").perform(on: store).isError)
        #expect(MemoryCommand.remember("I'm vegetarian").perform(on: store).result.hasPrefix("Already"))
        #expect(MemoryCommand.list.perform(on: store).result == "- I'm vegetarian")
        #expect(MemoryCommand.forget("vegetarian").perform(on: store).result == "Forgot: I'm vegetarian")
        #expect(MemoryCommand.forget("vegetarian").perform(on: store).isError)
        #expect(MemoryCommand.list.perform(on: store).result == "Nothing is saved yet.")
    }

    @Test func fuzzyMatchingFindsMemoriesByTheirWords() throws {
        let store = MemoryStore(url: nil)
        try store.add("I live in Pune, India", source: .user)
        try store.add("My partner's name is Sam", source: .user)
        #expect(try store.match("where I live").text == "I live in Pune, India")
        #expect(try store.match("partner name").text == "My partner's name is Sam")
        #expect(throws: MemoryError.notFound) { try store.match("favourite colour") }

        let updated = try store.update(matching: "Pune", to: "I live in Berlin")
        #expect(updated.old.text == "I live in Pune, India")
        #expect(store.all().map(\.text).contains("I live in Berlin"))
    }

    @Test func memoryToolsListAndUpdate() async throws {
        let store = MemoryStore(url: nil)
        try store.add("Prefers dark mode", source: .user)
        #expect(try await ListMemoriesTool(store: store).run([:]) == "- Prefers dark mode")
        let result = try await RememberTool(store: store).run(["memory": "dark mode", "text": "Prefers light mode"])
        #expect(result == "Updated: Prefers dark mode → Prefers light mode")
        #expect(store.tools().map(\.name).sorted() == MemoryStore.toolNames.sorted())
    }

    @Test func typedForgetNeedsAClearMatch() throws {
        let store = MemoryStore(url: nil)
        try store.add("I prefer short messages", source: .user)
        let outcome = MemoryCommand.forget("my last message").perform(on: store)
        #expect(outcome.isError)
        #expect(store.all().count == 1)
        #expect(MemoryCommand.forget("short messages").perform(on: store).isError == false)
        #expect(store.all().isEmpty)
    }

    @Test func approvalSummariesNameTheMatchedMemory() throws {
        let store = MemoryStore(url: nil)
        try store.add("I live in Pune, India", source: .user)
        #expect(ForgetTool(store: store).summary(for: ["text": "Pune"]) == "Forget — I live in Pune, India")
        let summary = RememberTool(store: store).summary(for: ["memory": "Pune", "text": "I live in Berlin"])
        #expect(summary == "Remember — I live in Pune, India → I live in Berlin")
    }
}
