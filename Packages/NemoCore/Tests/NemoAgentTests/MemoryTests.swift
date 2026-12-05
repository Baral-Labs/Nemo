import Foundation
import NemoAI
import Testing
@testable import NemoAgent

@Suite struct MemoryTests {
    @Test func normalizesAndDeduplicates() throws {
        let store = MemoryStore(url: nil)
        let first = try store.add("  I live in\n  Lisbon  ", source: .user)
        #expect(first.isNew && first.item.text == "I live in Lisbon")
        let again = try store.add("i live in lisbon", source: .assistant)
        #expect(!again.isNew && again.item.id == first.item.id)
        #expect(store.all().count == 1)
    }

    @Test func rejectsEmptyAndEnforcesLimits() throws {
        let store = MemoryStore(url: nil, maxItems: 2)
        #expect(throws: MemoryError.empty) { try store.add(" \n ", source: .user) }
        let long = try store.add(String(repeating: "a", count: 1000), source: .user)
        #expect(long.item.text.count == MemoryStore.maxLength)
        try store.add("b", source: .user)
        #expect(throws: MemoryError.full(limit: 2)) { try store.add("c", source: .user) }
    }

    @Test func persistsAcrossInstances() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "memory-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let item = try MemoryStore(url: url).add("Prefers metric units", source: .user, now: Date(timeIntervalSince1970: 1_700_000_000)).item
        let reloaded = MemoryStore(url: url)
        #expect(reloaded.all() == [item])
        reloaded.clear()
        #expect(MemoryStore(url: url).all().isEmpty)
    }

    @Test func updatesAndDeletes() throws {
        let store = MemoryStore(url: nil)
        let item = try store.add("Name is Sam", source: .user).item
        try store.update(id: item.id, text: "Name is Samira")
        #expect(store.all().first?.text == "Name is Samira")
        #expect(throws: MemoryError.notFound) { try store.update(id: UUID(), text: "x") }
        store.delete(id: item.id)
        #expect(store.all().isEmpty)
    }

    @Test func deleteMatchingNeedsExactlyOneMatch() throws {
        let store = MemoryStore(url: nil)
        try store.add("Likes tea", source: .user)
        try store.add("Likes tennis", source: .user)
        #expect(throws: MemoryError.notFound) { try store.delete(matching: "coffee") }
        #expect(throws: MemoryError.self) { try store.delete(matching: "likes t") }
        #expect(try store.delete(matching: "TEA").text == "Likes tea")
        #expect(store.all().map(\.text) == ["Likes tennis"])
    }

    @Test func exactMatchWinsOverSubstring() throws {
        let store = MemoryStore(url: nil)
        try store.add("Likes tea", source: .user)
        try store.add("Likes tea with milk", source: .user)
        #expect(try store.delete(matching: "likes tea").text == "Likes tea")
    }

    @Test func promptSectionListsFactsAndTrimsOldest() throws {
        #expect(AgentPrompt.memorySection([]) == nil)
        let items = ["one", "two", "three"].map { MemoryItem(text: $0, source: .user) }
        let section = try #require(AgentPrompt.memorySection(items))
        #expect(section.contains("- one\n- two\n- three"))
        let trimmed = try #require(AgentPrompt.memorySection(items, limit: 13))
        #expect(trimmed.contains("- two\n- three") && !trimmed.contains("- one"))
        #expect(AgentPrompt.addingMemory([], to: nil) == nil)
        #expect(AgentPrompt.addingMemory(items, to: "Base")?.hasPrefix("Base\n\n") == true)
    }

    @Test func toolsSaveAndForget() async throws {
        let store = MemoryStore(url: nil)
        let remember = RememberTool(store: store)
        let forget = ForgetTool(store: store)
        #expect(remember.risk == .write && forget.risk == .write)
        #expect(try await remember.run(["text": "Works at Acme"]) == "Saved: Works at Acme")
        #expect(try await remember.run(["text": "works at acme"]).hasPrefix("Already remembered"))
        #expect(store.all().first?.source == .assistant)
        await #expect(throws: ToolError.self) { try await remember.run([:]) }
        await #expect(throws: ToolError.self) { try await forget.run(["text": "nothing"]) }
        #expect(try await forget.run(["text": "acme"]) == "Forgot: Works at Acme")
        #expect(store.all().isEmpty)
    }

    @Test func registryCanExcludeTools() {
        let store = MemoryStore(url: nil)
        let registry = ToolRegistry([RememberTool(store: store), ForgetTool(store: store)])
        #expect(registry.excluding([RememberTool.toolName, ForgetTool.toolName]).isEmpty)
        #expect(registry.excluding([ForgetTool.toolName]).tools.map(\.name) == ["remember"])
    }

    @Test func unattendedRunsNeedPreApprovalToRemember() {
        let tool = RememberTool(store: MemoryStore(url: nil))
        #expect(UnattendedApproval(allowedTools: []).denialReason(for: tool, tainted: false) != nil)
        #expect(UnattendedApproval(allowedTools: ["remember"]).denialReason(for: tool, tainted: false) == nil)
        #expect(UnattendedApproval(allowedTools: ["remember"]).denialReason(for: tool, tainted: true) != nil)
    }
}
