import AppKit
import NemoAgent
import NemoAI
import NemoCore
import SwiftUI

/// `ai` (or Tab / "Ask AI" from the root): asks the default model and streams the answer in the panel.
/// The query field doubles as the follow-up box; ↵ sends it. `/model` lists the models to switch to.
@MainActor
final class QuickAIScopeProvider: ScopeProvider {
    let scope = SearchScope.ai
    let detailFillsPanel = true
    private let conversation = AIConversation(system: QuickAI.systemPrompt)
    private var pendingQuestion = ""
    /// The Quick AI model to restore once an AI command's conversation is replaced (`.some(nil)` = default).
    private var modelBeforeCommand: AIModelRef??
    /// Moves the conversation into the AI Chat window, where it's saved.
    var continueInChat: ([ChatMessage], AIModelRef?) -> Void = { _, _ in }

    private static let askKey = "ai.ask"
    private static let conversationKey = "ai.conversation"
    private static let setupKey = "ai.setup"
    private static let modelKeyPrefix = "ai.model:"

    func search(_ query: String) async -> [ResultSection] {
        if let filter = AIModelPicker.filter(in: query) {
            pendingQuestion = ""
            return modelSections(matching: filter)
        }
        pendingQuestion = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let item: SearchItem
        if pendingQuestion.isEmpty {
            item = SearchItem(stableKey: Self.conversationKey, title: conversation.isEmpty ? "Ask AI" : "Conversation",
                              subtitle: conversation.modelName, subtype: .systemCommand,
                              target: .command(id: Self.conversationKey), symbolName: "sparkles")
        } else {
            item = SearchItem(stableKey: Self.askKey, title: conversation.messages.isEmpty ? "Ask “\(pendingQuestion)”" : "Ask follow-up “\(pendingQuestion)”",
                              subtitle: conversation.modelName, subtype: .systemCommand,
                              target: .command(id: Self.askKey), symbolName: "sparkles")
        }
        return [ResultSection("Ask AI", items: [item])]
    }

    /// The model picker shows what's known at once, then refreshes after fetching empty providers' models.
    func searchUpdates(_ query: String) -> AsyncStream<[ResultSection]> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                continuation.yield(await self.search(query))
                if let filter = AIModelPicker.filter(in: query), await AISettings.shared.fetchMissingModels(), !Task.isCancelled {
                    continuation.yield(self.modelSections(matching: filter))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func modelSections(matching filter: String) -> [ResultSection] {
        let configuration = AISettings.shared.configuration
        guard !configuration.allModels.isEmpty else {
            let setup = SearchItem(stableKey: Self.setupKey, title: "Add an AI Provider", subtitle: "Settings › AI",
                                   subtype: .systemCommand, target: .command(id: Self.setupKey), symbolName: "key")
            return [ResultSection("Switch Model", items: [setup])]
        }
        let current = conversation.resolvedModel
        let items = AIModelPicker.models(in: configuration, matching: filter).map { ref in
            SearchItem(stableKey: Self.modelKeyPrefix + ref.storageKey, title: ref.modelID,
                       subtitle: configuration.provider(id: ref.providerID)?.name, subtype: .systemCommand,
                       target: .command(id: Self.modelKeyPrefix + ref.storageKey),
                       symbolName: ref == current ? "checkmark.circle.fill" : "cpu",
                       accessory: ref == current ? "Current" : "Model")
        }
        return [ResultSection("Switch Model", items: items)]
    }

    private func modelRef(for item: SearchItem) -> AIModelRef? {
        guard item.stableKey.hasPrefix(Self.modelKeyPrefix) else { return nil }
        return AIModelRef(storageKey: String(item.stableKey.dropFirst(Self.modelKeyPrefix.count)))
    }

    /// Makes `ref` the default model; Quick AI (including a running AI command's conversation) follows it.
    private func switchModel(to ref: AIModelRef) {
        AISettings.shared.configuration.defaultModel = ref
        conversation.model = nil
        if modelBeforeCommand != nil { modelBeforeCommand = .some(nil) }
    }

    private func showModelPicker(context: ScopeActionContext) {
        context.setQuery(AIModelPicker.query)
    }

    /// Footer status: the model Quick AI is using; clicking it opens the picker.
    func footerStatus(context: ScopeActionContext) -> LauncherAction? {
        LauncherAction(id: "model", title: conversation.modelName, symbol: "cpu", shortcut: "⌘M") {
            self.showModelPicker(context: context)
        }
    }

    /// Starts a fresh conversation with an AI command's rendered prompt, on the command's model.
    func run(prompt: String, system: String, model: AIModelRef) {
        conversation.reset()
        modelBeforeCommand = modelBeforeCommand ?? conversation.model
        conversation.system = system
        conversation.model = model
        conversation.ask(prompt)
    }

    /// Goes back to plain Quick AI after an AI command borrowed the conversation.
    private func startFresh() {
        conversation.reset()
        conversation.system = QuickAI.systemPrompt
        if let modelBeforeCommand {
            conversation.model = modelBeforeCommand
            self.modelBeforeCommand = nil
        }
    }

    func submit(_ query: String, context: ScopeActionContext) -> Bool {
        if AIModelPicker.filter(in: query) != nil {
            context.setQuery(query)
            return true
        }
        startFresh()
        conversation.ask(query)
        context.setQuery("")
        return true
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        switch item.stableKey {
        case Self.askKey: "Ask"
        case Self.conversationKey: conversation.lastAnswer == nil ? nil : "Copy Answer"
        case Self.setupKey: "Open AI Settings"
        default: item.stableKey.hasPrefix(Self.modelKeyPrefix) ? "Use Model" : nil
        }
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        if let ref = modelRef(for: item) {
            switchModel(to: ref)
            context.setQuery("")
            return true
        }
        switch item.stableKey {
        case Self.setupKey:
            openAISettings(context: context)
            return true
        case Self.askKey:
            guard AISettings.shared.isConfigured else {
                openAISettings(context: context)
                return true
            }
            conversation.ask(pendingQuestion)
            context.setQuery("")
            return true
        case Self.conversationKey:
            if let answer = conversation.lastAnswer {
                context.copyWithHUD(answer)
            } else if !AISettings.shared.isConfigured {
                openAISettings(context: context)
            }
            return true
        default:
            return false
        }
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        // Picker rows show as a plain list.
        guard item.stableKey == Self.askKey || item.stableKey == Self.conversationKey else { return nil }
        return AnyView(QuickAITranscriptView(conversation: conversation, isConfigured: AISettings.shared.isConfigured))
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        var actions: [LauncherAction] = []
        if modelRef(for: item) != nil || item.stableKey == Self.setupKey {
            actions.append(LauncherAction(id: "aiSettings", title: "AI Settings…", symbol: "gearshape", shortcut: "⌘,") {
                self.openAISettings(context: context)
            })
            return actions
        }
        if let request = conversation.pendingApproval {
            actions.append(LauncherAction(id: "approveTool", title: "Allow \(request.toolTitle)", symbol: "checkmark", shortcut: "⌘↵") { [conversation] in
                conversation.approve(.allowOnce)
                context.refresh()
            })
            if request.canAlwaysAllow {
                actions.append(LauncherAction(id: "alwaysAllowTool", title: "Always Allow \(request.toolTitle)", symbol: "checkmark.seal",
                                              shortcut: "⇧⌘↵") { [conversation] in
                    conversation.approve(.allowAlways)
                    context.refresh()
                })
            }
            actions.append(LauncherAction(id: "denyTool", title: "Deny", symbol: "hand.raised", shortcut: "⌃D") { [conversation] in
                conversation.approve(.deny)
                context.refresh()
            })
        }
        if let answer = conversation.lastAnswer {
            actions.append(LauncherAction(id: "copyAnswer", title: "Copy Answer", symbol: "doc.on.doc", shortcut: "⇧⌘C") {
                context.copyWithHUD(answer)
            })
            actions.append(LauncherAction(id: "pasteAnswer", title: "Paste Answer", symbol: "doc.on.clipboard", shortcut: "⌥↵") {
                context.paste(answer)
            })
        }
        if conversation.isStreaming {
            actions.append(LauncherAction(id: "stop", title: "Stop", symbol: "stop.fill", shortcut: "⌃C") { [conversation] in
                conversation.stop()
                context.refresh()
            })
        } else if conversation.error != nil || conversation.messages.last?.role == .assistant {
            actions.append(LauncherAction(id: "retry", title: "Regenerate", symbol: "arrow.clockwise", shortcut: "⌘R") { [conversation] in
                conversation.retry()
                context.refresh()
            })
        }
        if !conversation.messages.isEmpty, !conversation.isStreaming {
            actions.append(LauncherAction(id: "continueInChat", title: "Continue in Chat", symbol: "bubble.left.and.text.bubble.right",
                                          shortcut: "⌘↵") { [conversation] in
                self.continueInChat(conversation.messages, conversation.model)
                self.startFresh()
            })
        }
        if !conversation.isEmpty {
            actions.append(LauncherAction(id: "newConversation", title: "New Conversation", symbol: "plus.bubble", shortcut: "⌘N") {
                self.startFresh()
                context.setQuery("")
            })
        }
        if !AISettings.shared.configuration.allModels.isEmpty {
            actions.append(LauncherAction(id: "changeModel", title: "Change Model…", symbol: "cpu", shortcut: "⌘M") {
                self.showModelPicker(context: context)
            })
        }
        actions.append(LauncherAction(id: "aiSettings", title: "AI Settings…", symbol: "gearshape", shortcut: "⌘,") {
            self.openAISettings(context: context)
        })
        return actions
    }

    private func openAISettings(context: ScopeActionContext) {
        context.close()
        if let url = URL(string: "nemo://settings/ai") { NSWorkspace.shared.open(url) }
    }
}

private struct QuickAITranscriptView: View {
    let conversation: AIConversation
    let isConfigured: Bool

    var body: some View {
        if !isConfigured {
            placeholder(symbol: "key", title: "Set up AI", message: "Add an API key or link a Claude, OpenAI or GitHub Copilot subscription in Settings › AI, then press ↵.")
        } else if conversation.isEmpty {
            placeholder(symbol: "sparkles", title: "Ask anything", message: "Type a question and press ↵. Using \(conversation.modelName).")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(conversation.messages.filter { $0.role != .tool }) { message in
                            messageView(message)
                        }
                        if let request = conversation.pendingApproval {
                            ToolApprovalCard(request: request, showsShortcuts: true) { conversation.approve($0) }
                                .id(request.id)
                        }
                        if conversation.isStreaming {
                            if !conversation.streamingText.isEmpty {
                                MarkdownView(text: conversation.streamingText)
                            } else if !conversation.isToolBusy {
                                ProgressView().controlSize(.small)
                            }
                        }
                        if let error = conversation.error {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .font(.system(size: 13))
                    .padding(16)
                }
                .onChange(of: conversation.streamingText) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: conversation.messages.count) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: conversation.pendingApproval?.id) { proxy.scrollTo("end", anchor: .bottom) }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func messageView(_ message: ChatMessage) -> some View {
        switch message.role {
        case .user:
            Text(message.content)
                .font(.system(size: 13, weight: .semibold))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if !message.content.isEmpty {
                    MarkdownView(text: message.content)
                }
                ToolSteps(message: message, conversation: conversation, compact: true)
            }
        default:
            EmptyView()
        }
    }

    private func placeholder(symbol: String, title: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
