import Foundation
import Observation
import OSLog
import NemoAI
import NemoCore

/// State for the AI Chat window: saved threads, the selected one, and its live conversation.
/// A thread is written to disk when its first prompt is sent, then kept in sync after every turn.
@MainActor @Observable
final class ChatStore {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "AIChat")

    private(set) var threads: [ChatThread] = []
    private(set) var selectedID: String?
    private(set) var conversation: AIConversation
    /// Text for the composer, set by a `nemo://chat?prompt=` link or an intent. The composer takes it (and clears it); it's never sent automatically.
    var pendingDraft: String?
    var searchText = "" {
        didSet { reloadThreads() }
    }

    @ObservationIgnored private let store: ChatHistoryStore?
    @ObservationIgnored private var writes: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(url: URL = AppPaths.aiChats) {
        do {
            store = try ChatHistoryStore(url: url)
        } catch {
            Self.logger.error("Couldn't open chat history: \(error.localizedDescription, privacy: .public)")
            store = nil
        }
        conversation = AIConversation(system: QuickAI.chatSystemPrompt)
        conversation = makeConversation(model: nil)
        reloadThreads()
    }

    var selectedThread: ChatThread? { threads.first { $0.id == selectedID } }

    /// Starts an empty chat; it's saved once a prompt is sent.
    func newChat() {
        let model = conversation.model
        conversation.stop()
        selectedID = nil
        conversation = makeConversation(model: model)
    }

    func select(_ id: String?) {
        guard id != selectedID else { return }
        guard let id else { return newChat() }
        conversation.stop()
        selectedID = id
        let model = threads.first { $0.id == id }?.model
        let conversation = makeConversation(model: model)
        self.conversation = conversation
        Task {
            await writes?.value
            guard let messages = try? await store?.messages(in: id), selectedID == id else { return }
            conversation.load(messages)
        }
    }

    /// Saves `messages` (e.g. from Quick AI) as a new thread and selects it.
    func importConversation(_ messages: [ChatMessage], model: AIModelRef?) {
        let saved = messages.filter { $0.role != .system }
        newChat()
        conversation.model = model
        guard !saved.isEmpty else { return }
        conversation.load(saved)
        persist(saved)
    }

    func setModel(_ model: AIModelRef?) {
        conversation.model = model
        guard let id = selectedID else { return }
        enqueue { try await $0.setModel(model, for: id) }
        if let index = threads.firstIndex(where: { $0.id == id }) { threads[index].model = model }
    }

    func rename(_ id: String, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = threads.firstIndex(where: { $0.id == id }) { threads[index].title = trimmed }
        enqueue { try await $0.rename(id, to: trimmed) }
    }

    func delete(_ id: String) {
        threads.removeAll { $0.id == id }
        if selectedID == id { newChat() }
        enqueue { try await $0.delete(id) }
    }

    func reloadThreads() {
        let text = searchText
        searchTask?.cancel()
        searchTask = Task {
            await writes?.value
            guard let found = try? await store?.search(text), !Task.isCancelled else { return }
            threads = found
        }
    }

    private func makeConversation(model: AIModelRef?) -> AIConversation {
        let conversation = AIConversation(system: QuickAI.chatSystemPrompt, model: model)
        conversation.onMessagesChanged = { [weak self, weak conversation] messages in
            guard let self, conversation === self.conversation else { return }
            self.persist(messages)
        }
        return conversation
    }

    private func persist(_ messages: [ChatMessage]) {
        let model = conversation.model
        let id: String
        if let selectedID {
            id = selectedID
        } else {
            guard let prompt = messages.first(where: { $0.role == .user })?.content else { return }
            id = UUID().uuidString
            selectedID = id
            let thread = ChatThread(id: id, title: ChatThread.title(for: prompt), model: model)
            threads.insert(thread, at: 0)
            enqueue { _ = try await $0.createChat(id: id, title: thread.title, model: model) }
        }
        enqueue { try await $0.sync(messages, to: id) }
        if let index = threads.firstIndex(where: { $0.id == id }), index != 0 {
            var thread = threads.remove(at: index)
            thread.updatedAt = Date()
            threads.insert(thread, at: 0)
        }
    }

    /// Runs writes one after another so a thread is created before its messages are synced.
    private func enqueue(_ operation: @escaping @Sendable (ChatHistoryStore) async throws -> Void) {
        guard let store else { return }
        let previous = writes
        writes = Task {
            await previous?.value
            do {
                try await operation(store)
            } catch {
                Self.logger.error("Chat history write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
