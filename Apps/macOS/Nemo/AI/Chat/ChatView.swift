import AppKit
import NemoAI
import NemoCore
import SwiftUI
import UniformTypeIdentifiers

/// The AI Chat window: saved chats in the sidebar, the transcript and a composer on the right.
struct ChatView: View {
    @Bindable var store: ChatStore
    @State private var renaming: ChatThread?
    @State private var renameText = ""

    var body: some View {
        NavigationSplitView {
            ChatSidebar(store: store, onRename: beginRename)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
        } detail: {
            ChatDetailView(store: store, conversation: store.conversation)
                .id(ObjectIdentifier(store.conversation))
        }
        .searchable(text: $store.searchText, placement: .sidebar, prompt: "Search Chats")
        .alert("Rename Chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Rename") {
                if let renaming { store.rename(renaming.id, to: renameText) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func beginRename(_ thread: ChatThread) {
        renameText = thread.title
        renaming = thread
    }
}

// MARK: - Sidebar

private struct ChatSidebar: View {
    let store: ChatStore
    let onRename: (ChatThread) -> Void

    var body: some View {
        List(selection: Binding(get: { store.selectedID }, set: { store.select($0) })) {
            ForEach(Self.groups(store.threads), id: \.title) { group in
                Section(group.title) {
                    ForEach(group.threads) { thread in
                        Text(thread.title)
                            .lineLimit(1)
                            .tag(thread.id)
                            .contextMenu {
                                Button("Rename…") { onRename(thread) }
                                Button("Copy Link") { copyLink(thread) }
                                Divider()
                                Button("Delete", role: .destructive) { store.delete(thread.id) }
                            }
                    }
                }
            }
        }
        .onDeleteCommand {
            if let id = store.selectedID { store.delete(id) }
        }
        .overlay {
            if store.threads.isEmpty {
                Text(store.searchText.isEmpty ? "No chats yet" : "No matches")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .toolbar {
            ToolbarItem {
                Button("New Chat", systemImage: "square.and.pencil") { store.newChat() }
                    .help("New Chat (⌘N)")
            }
        }
    }

    private func copyLink(_ thread: ChatThread) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(AppIdentity.urlScheme)://chat/\(thread.id)", forType: .string)
    }

    struct Group {
        let title: String
        let threads: [ChatThread]
    }

    static func groups(_ threads: [ChatThread], now: Date = Date(), calendar: Calendar = .current) -> [Group] {
        let today = calendar.startOfDay(for: now)
        let buckets: [(String, Date)] = [
            ("Today", today),
            ("Yesterday", calendar.date(byAdding: .day, value: -1, to: today) ?? today),
            ("Previous 7 Days", calendar.date(byAdding: .day, value: -7, to: today) ?? today),
            ("Previous 30 Days", calendar.date(byAdding: .day, value: -30, to: today) ?? today),
            ("Older", .distantPast),
        ]
        var grouped: [String: [ChatThread]] = [:]
        for thread in threads {
            let title = buckets.first { thread.updatedAt >= $0.1 }?.0 ?? "Older"
            grouped[title, default: []].append(thread)
        }
        return buckets.compactMap { bucket in grouped[bucket.0].map { Group(title: bucket.0, threads: $0) } }
    }
}

// MARK: - Detail

private struct ChatDetailView: View {
    let store: ChatStore
    let conversation: AIConversation
    @State private var draft = ""
    @State private var attachments: [AIAttachment] = []
    @State private var editingID: UUID?
    @State private var isDropTargeted = false
    @State private var contextNotice: String?
    @State private var gatheringContext = false
    @FocusState private var composerFocused: Bool

    private var isConfigured: Bool { AISettings.shared.isConfigured }

    var body: some View {
        VStack(spacing: 0) {
            if !isConfigured {
                ChatPlaceholder(symbol: "key", title: "Set up AI",
                                message: "Add an API key or link a Claude, OpenAI or GitHub Copilot subscription to start chatting.") {
                    Button("Open AI Settings") { openAISettings() }
                        .buttonStyle(.borderedProminent)
                }
            } else if conversation.isEmpty {
                ChatPlaceholder(symbol: "sparkles", title: "How can I help?",
                                message: "Using \(conversation.modelName). Drop files or images here to include them.") { EmptyView() }
            } else {
                ChatTranscript(conversation: conversation, onEdit: beginEdit)
            }
            ChatComposer(text: $draft, attachments: $attachments, isEditing: editingID != nil,
                         isStreaming: conversation.isStreaming, canSend: isConfigured,
                         contextNotice: contextNotice, gatheringContext: gatheringContext,
                         focused: $composerFocused, send: send, stop: conversation.stop,
                         cancelEdit: cancelEdit, attach: chooseFiles, addContext: addContext) {
                ModelMenu(store: store, conversation: conversation)
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in addFiles([url]) }
                }
            }
            return true
        }
        .navigationTitle(store.selectedThread?.title ?? "New Chat")
        .navigationSubtitle(conversation.modelName)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if conversation.isStreaming {
                    Button("Stop", systemImage: "stop.circle") { conversation.stop() }
                        .keyboardShortcut(".", modifiers: .command)
                } else if !conversation.messages.isEmpty {
                    Button("Regenerate", systemImage: "arrow.clockwise") { conversation.retry() }
                        .keyboardShortcut("r", modifiers: .command)
                }
            }
        }
        .onAppear {
            composerFocused = true
            takePendingDraft()
        }
        .onChange(of: store.pendingDraft) { takePendingDraft() }
    }

    private func takePendingDraft() {
        guard let pending = store.pendingDraft else { return }
        store.pendingDraft = nil
        draft = pending
        editingID = nil
        composerFocused = true
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConfigured, !conversation.isStreaming, !text.isEmpty || !attachments.isEmpty else { return }
        let prompt = text.isEmpty ? "Describe the attached file." : text
        if let editingID {
            conversation.edit(editingID, to: prompt)
        } else {
            conversation.ask(prompt, attachments: attachments)
        }
        draft = ""
        attachments = []
        editingID = nil
        contextNotice = nil
    }

    private func addContext(_ context: ChatContext) {
        guard !gatheringContext else { return }
        gatheringContext = true
        contextNotice = nil
        Task {
            defer { gatheringContext = false }
            do {
                attachments.append(try await ContextGatherer.gather(context))
            } catch is CancellationError {
                return
            } catch {
                contextNotice = error.localizedDescription
            }
            composerFocused = true
        }
    }

    private func beginEdit(_ message: ChatMessage) {
        editingID = message.id
        draft = message.content
        composerFocused = true
    }

    private func cancelEdit() {
        editingID = nil
        draft = ""
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .text, .sourceCode, .json]
        if panel.runModal() == .OK { addFiles(panel.urls) }
    }

    private func addFiles(_ urls: [URL]) {
        for url in urls {
            if let attachment = ChatAttachmentLoader.load(url) {
                attachments.append(attachment)
            } else {
                NSSound.beep()
            }
        }
    }

    private func openAISettings() {
        if let url = URL(string: "\(AppIdentity.urlScheme)://settings/ai") { NSWorkspace.shared.open(url) }
    }
}

private struct ModelMenu: View {
    let store: ChatStore
    let conversation: AIConversation

    var body: some View {
        let configuration = AISettings.shared.configuration
        Menu {
            Button {
                store.setModel(nil)
            } label: {
                if conversation.model == nil { Label("Default", systemImage: "checkmark") } else { Text("Default") }
            }
            Divider()
            ForEach(configuration.allModels, id: \.self) { ref in
                Button {
                    store.setModel(ref)
                } label: {
                    if conversation.model == ref {
                        Label(configuration.displayName(for: ref), systemImage: "checkmark")
                    } else {
                        Text(configuration.displayName(for: ref))
                    }
                }
            }
        } label: {
            Text(conversation.modelName)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .help("Model")
        .disabled(configuration.allModels.isEmpty)
    }
}

private struct ChatPlaceholder<Accessory: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.title2.weight(.semibold))
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            accessory()
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

// MARK: - Transcript

private struct ChatTranscript: View {
    let conversation: AIConversation
    let onEdit: (ChatMessage) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(conversation.messages.filter { $0.role != .tool }) { message in
                        ChatMessageRow(message: message, conversation: conversation,
                                       isLastAnswer: message.id == lastAnswerID,
                                       isStreaming: conversation.isStreaming,
                                       onEdit: { onEdit(message) }, onRegenerate: conversation.retry)
                    }
                    if let request = conversation.pendingApproval {
                        ToolApprovalCard(request: request) { conversation.approve($0) }
                            .id(request.id)
                    }
                    if conversation.isStreaming {
                        if !conversation.streamingText.isEmpty {
                            MarkdownView(text: conversation.streamingText)
                        } else if !conversation.isToolBusy {
                            ProgressView().controlSize(.small).padding(.leading, 2)
                        }
                    }
                    if let error = conversation.error {
                        HStack(alignment: .firstTextBaseline) {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                            Spacer()
                            Button("Try Again") { conversation.retry() }
                        }
                        .padding(10)
                        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .font(.system(size: 13.5))
                .frame(maxWidth: 760)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: conversation.streamingText) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: conversation.messages.count) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: conversation.pendingApproval?.id) { proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    /// The last assistant message with text, which gets the Regenerate button once the turn is over.
    private var lastAnswerID: UUID? {
        guard let last = conversation.messages.last(where: { $0.role == .user || ($0.role == .assistant && !$0.content.isEmpty) }),
              last.role == .assistant else { return nil }
        return last.id
    }
}

private struct ChatMessageRow: View {
    let message: ChatMessage
    let conversation: AIConversation
    let isLastAnswer: Bool
    let isStreaming: Bool
    let onEdit: () -> Void
    let onRegenerate: () -> Void
    @State private var hovering = false

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 4) {
                if !message.attachments.isEmpty {
                    AttachmentChips(attachments: message.attachments, onRemove: nil)
                }
                Text(message.content)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                rowActions {
                    iconButton("Edit", "pencil", action: onEdit).disabled(isStreaming)
                    iconButton("Copy", "doc.on.doc") { copy(message.content) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 60)
            .onHover { hovering = $0 }
        case .assistant:
            VStack(alignment: .leading, spacing: 4) {
                if !message.content.isEmpty {
                    MarkdownView(text: message.content)
                }
                ToolSteps(message: message, conversation: conversation)
                    .padding(.top, message.content.isEmpty ? 0 : 6)
                if !message.content.isEmpty {
                    rowActions {
                        iconButton("Copy", "doc.on.doc") { copy(message.content) }
                        if isLastAnswer {
                            iconButton("Regenerate", "arrow.clockwise", action: onRegenerate).disabled(isStreaming)
                        }
                    }
                }
            }
            .onHover { hovering = $0 }
        default:
            EmptyView()
        }
    }

    private func rowActions<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 2) { content() }
            .opacity(hovering || isLastAnswer ? 1 : 0)
            .frame(height: 20)
    }

    private func iconButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 22, height: 20)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(title)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - Composer

/// One rounded box, as in Copilot Chat: attachments on top, the message, then a row with
/// attach/context on the left and the model picker and send button on the right.
private struct ChatComposer<ModelPicker: View>: View {
    @Binding var text: String
    @Binding var attachments: [AIAttachment]
    let isEditing: Bool
    let isStreaming: Bool
    let canSend: Bool
    let contextNotice: String?
    let gatheringContext: Bool
    var focused: FocusState<Bool>.Binding
    let send: () -> Void
    let stop: () -> Void
    let cancelEdit: () -> Void
    let attach: () -> Void
    let addContext: (ChatContext) -> Void
    @ViewBuilder let modelPicker: () -> ModelPicker

    private var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isEditing {
                HStack {
                    Label("Editing message — sending replaces it and everything after", systemImage: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", action: cancelEdit).buttonStyle(.link).font(.caption)
                }
                .padding(.horizontal, 4)
            }
            if let contextNotice {
                Label(contextNotice, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 8) {
                if !attachments.isEmpty {
                    AttachmentChips(attachments: attachments) { id in attachments.removeAll { $0.id == id } }
                }
                field
                bottomRow
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(.background.opacity(0.7), in: shape)
            .overlay {
                shape.strokeBorder(focused.wrappedValue ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor),
                                   lineWidth: focused.wrappedValue ? 1.5 : 1)
            }
            .contentShape(shape)
            .onTapGesture { focused.wrappedValue = true }
            .animation(.easeOut(duration: 0.12), value: focused.wrappedValue)
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
    }

    private var field: some View {
        ChatInput(text: $text, focused: focused,
                  placeholder: isEditing ? "Edit message" : "Ask anything",
                  canSend: canSend && hasContent && !isStreaming,
                  send: send, cancelEdit: isEditing ? cancelEdit : nil)
    }

    private var bottomRow: some View {
        HStack(spacing: 10) {
            Button(action: attach) {
                Image(systemName: "paperclip")
            }
            .buttonStyle(.borderless)
            .help("Attach Files")
            .disabled(isEditing)

            Menu {
                ForEach(ChatContext.allCases) { context in
                    Button(context.title, systemImage: context.symbol) { addContext(context) }
                }
            } label: {
                if gatheringContext {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "at")
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add Context")
            .disabled(isEditing || gatheringContext)

            Spacer(minLength: 8)

            modelPicker()

            sendButton
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private var sendButton: some View {
        if isStreaming {
            Button(action: stop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Stop (⌘.)")
        } else {
            let enabled = hasContent && canSend
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(enabled ? Color.white : Color.secondary)
                    .frame(width: 24, height: 24)
                    .background(enabled ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .help("Send (↵) · New line (⇧↵)")
        }
    }
}

private struct AttachmentChips: View {
    let attachments: [AIAttachment]
    let onRemove: ((UUID) -> Void)?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { attachment in
                    HStack(spacing: 5) {
                        if attachment.kind == .image, let image = NSImage(data: attachment.data) {
                            Image(nsImage: image).resizable().scaledToFill()
                                .frame(width: 22, height: 22)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        } else {
                            Image(systemName: "doc.text").foregroundStyle(.secondary)
                        }
                        Text(attachment.name).lineLimit(1).font(.caption)
                        if let onRemove {
                            Button {
                                onRemove(attachment.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                }
            }
        }
    }
}

// MARK: - Attachments

enum ChatAttachmentLoader {
    static let maxImageBytes = 15_000_000
    static let maxTextBytes = 400_000
    private static let sendableImageTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// Images become image attachments (converted to JPEG if the provider can't take the format);
    /// UTF-8 text files become text attachments. Anything else is rejected.
    static func load(_ url: URL) -> AIAttachment? {
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        let name = url.lastPathComponent
        if type.conforms(to: .image) {
            guard let data = try? Data(contentsOf: url), data.count <= maxImageBytes else { return nil }
            if let mime = type.preferredMIMEType, sendableImageTypes.contains(mime) {
                return AIAttachment(kind: .image, name: name, mimeType: mime, data: data)
            }
            guard let rep = NSBitmapImageRep(data: data),
                  let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return nil }
            return AIAttachment(kind: .image, name: name, mimeType: "image/jpeg", data: jpeg)
        }
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxTextBytes,
              let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { return nil }
        return .text(text, name: name)
    }
}
