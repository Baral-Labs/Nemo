import AppKit
import NemoHermes
import SwiftUI
import UniformTypeIdentifiers

struct HermesChatView: View {
    @Bindable var coordinator: HermesChatCoordinator
    @State private var renaming: HermesSidebarSession?
    @State private var deleting: HermesSidebarSession?
    @State private var renameText = ""
    @FocusState private var searchFocused: Bool

    private var groups: [HermesSidebarModel.Group] {
        var rows = coordinator.remote.sessions
        if let key = coordinator.selectedKey, let profile = coordinator.selectedProfile,
           !rows.contains(where: { $0["id"].text == key && ($0["_nemo_profile"].text ?? $0["profile"].text ?? coordinator.remote.defaultProfile) == profile }) {
            rows.insert(.object(["id": .string(key), "_nemo_profile": .string(profile),
                                 "title": .string(coordinator.remote.reducer?.title ?? "New Session")]), at: 0)
        }
        return HermesSidebarModel.groups(rows: rows, projects: coordinator.remote.projects,
                                  defaultProfile: coordinator.remote.defaultProfile, search: coordinator.search)
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
            TextField("Search Sessions", text: $coordinator.search)
                .textFieldStyle(.roundedBorder).focused($searchFocused).padding(10)
            List(selection: Binding(get: { coordinator.selectedID }, set: { coordinator.select($0) })) {
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.sessions) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title).lineLimit(1)
                                if let date = row.updated {
                                    Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .tag(row.id)
                            .contextMenu {
                                Button("Rename…") { renaming = row; renameText = row.title }
                                Button("Delete…", role: .destructive) { deleting = row }
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if groups.isEmpty {
                    Text(coordinator.search.isEmpty ? "No sessions yet" : "No matches")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
            .toolbar {
                ToolbarItem {
                    Button("New Session", systemImage: "square.and.pencil") { coordinator.newSession() }
                        .keyboardShortcut("n", modifiers: .command)
                        .help("New Session (⌘N)")
                        .disabled(coordinator.busy)
                }
                ToolbarItem {
                    Button("Search Sessions", systemImage: "magnifyingglass") { searchFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                }
            }
        } detail: {
            HermesChatDetail(coordinator: coordinator)
        }
        .alert("Rename Session", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Rename") { if let renaming { coordinator.rename(renaming, title: renameText) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Delete Session?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let deleting { coordinator.delete(deleting) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("This deletes the session from the Hermes server.") }
    }
}

private struct HermesChatDetail: View {
    @Bindable var coordinator: HermesChatCoordinator
    @FocusState private var focused: Bool
    @State private var detailsPresented = false
    @State private var dropTargeted = false
    @State private var dismissedDraft: String?
    @State private var selectedSuggestion = 0
    @State private var viewingSkill: HermesSuggestion?
    @State private var showingMemory = false
    private var remote: HermesSessionController { coordinator.remote }
    private var running: Bool { remote.reducer?.isRunning == true }
    private var items: [HermesTranscriptEvent] {
        HermesHistoryProjection.items(remote.history, live: remote.displayItems, snapshot: remote.snapshot,
                                      inFlightUserID: remote.initialInFlightUserID)
    }
    private var canSend: Bool { coordinator.selectedID != nil && remote.state == .connected && !coordinator.busy && !coordinator.sending && !coordinator.preparingFiles && coordinator.readingFiles == 0 && !coordinator.gatheringContext }
    private var suggestions: [HermesSuggestion] { HermesSuggestion.matching(coordinator.draft, in: remote.suggestions) }
    private var showingSuggestions: Bool { !suggestions.isEmpty && dismissedDraft != coordinator.draft && canSend }
    private var selectedRow: HermesSidebarSession? {
        HermesSidebarModel.groups(rows: remote.sessions, projects: remote.projects, defaultProfile: remote.defaultProfile, search: "")
            .flatMap(\.sessions).first { $0.id == coordinator.selectedID }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let error = coordinator.error ?? remote.lastError.map(HermesChatError.message) ?? remote.historyError.map(HermesChatError.message) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            if coordinator.selectedID == nil {
                ContentUnavailableView("Select a Session", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Choose a session or start a new one."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if coordinator.busy && items.isEmpty {
                ProgressView("Opening Session…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HermesTranscript(coordinator: coordinator, items: items, running: running, generatingTool: remote.reducer?.generatingTool == true,
                                 hasPendingRequest: !remote.serverRequests.isEmpty || remote.items.contains { item in
                                     switch item.kind {
                                     case .approval(let request), .clarify(let request): return !request.settled
                                     default: return false
                                     }
                                 })
                    .id(coordinator.selectedID)
            }
            composer
        }
        .navigationTitle(remote.reducer?.title ?? "Hermes")
        .alert("Change Model?", isPresented: Binding(get: { coordinator.modelConfirmation != nil },
                                                      set: { if !$0 { coordinator.modelConfirmation = nil } })) {
            Button("Change Model") {
                if let confirmation = coordinator.modelConfirmation { coordinator.setModel(confirmation.option, confirmation: confirmation) }
            }
            Button("Cancel", role: .cancel) { coordinator.modelConfirmation = nil }
        } message: { Text(coordinator.modelConfirmation?.message ?? "Confirm this model change?") }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .png, .tiff], isTargeted: $dropTargeted) { providers in
            guard coordinator.selectedID != nil else { return false }
            let owner = coordinator.selectionGeneration
            for provider in providers {
                coordinator.readingFiles += 1
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        Task { @MainActor in
                            guard coordinator.selectionGeneration == owner else { return }
                            if let url { addURLs([url]) } else { coordinator.contextNotice = "Could not read the dropped file." }
                            coordinator.readingFiles -= 1
                        }
                    }
                } else {
                    let type = provider.hasItemConformingToTypeIdentifier(UTType.png.identifier) ? UTType.png : UTType.tiff
                    provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                        Task { @MainActor in
                            guard coordinator.selectionGeneration == owner else { return }
                            if let data {
                                coordinator.addFiles([(data, "Dropped image.\(type.preferredFilenameExtension ?? "png")")])
                            } else { coordinator.contextNotice = "Could not read the dropped image." }
                            coordinator.readingFiles -= 1
                        }
                    }
                }
            }
            return true
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Menu("Hermes", systemImage: "ellipsis.circle") {
                    Toggle("Let this Hermes server read this Mac's upcoming calendar events",
                           isOn: Binding(get: { remote.remoteCapabilitiesEnabled }, set: { remote.remoteCapabilitiesEnabled = $0 }))
                        .disabled(!remote.remoteCapabilitiesAvailable)
                        .help("Off by default, separately for each server. Read-only, only while this Chat is open; macOS Calendar permission still applies.")
                    Text("Calendar access: \(remote.remoteStatus.label)")
                    Button("Hermes memory (on your server)…", systemImage: "brain") { showingMemory = true }
                        .disabled(remote.state != .connected || coordinator.selectedID == nil)
                    Button("Open in Dashboard", systemImage: "safari") {
                        if let url = remote.dashboardURL { NSWorkspace.shared.open(url) }
                    }.disabled(remote.dashboardURL == nil)
                }.help("Hermes actions")
            }
            ToolbarItem(placement: .automatic) {
                Button { detailsPresented.toggle() } label: { sessionBar }
                    .buttonStyle(.plain)
                    .help("Session details")
                    .popover(isPresented: $detailsPresented) { sessionDetails }
            }
            if running {
                ToolbarItem(placement: .primaryAction) {
                    Button("Stop", systemImage: "stop.circle") { coordinator.stop() }
                        .keyboardShortcut(".", modifiers: .command)
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: coordinator.selectedID) { focused = true }
        .onChange(of: coordinator.draft) { selectedSuggestion = 0; dismissedDraft = nil }
        .sheet(isPresented: $showingMemory) { HermesMemorySheet(remote: remote) }
        .sheet(item: $viewingSkill) { skill in HermesSkillSheet(remote: remote, skill: skill) }
    }

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let hasText = !coordinator.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !coordinator.context.isEmpty || !coordinator.files.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            if let notice = coordinator.contextNotice {
                Label(notice, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if !coordinator.queued.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(coordinator.queued) { item in
                            HStack(spacing: 5) {
                                Text(item.text.isEmpty ? "Attachment" : item.text).lineLimit(1).frame(maxWidth: 220)
                                Button { coordinator.removeQueued(item.id) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.borderless).help("Remove queued prompt")
                            }.font(.caption).foregroundStyle(.secondary).padding(6).background(.quaternary.opacity(0.5), in: Capsule())
                        }
                    }
                }.accessibilityLabel("Queued prompts")
            }
            if !coordinator.context.isEmpty {
                AttachmentChips(attachments: coordinator.context) { id in coordinator.context.removeAll { $0.id == id } }
            }
            if !coordinator.files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(coordinator.files) { file in
                            HStack(spacing: 5) {
                                if file.image, let image = NSImage(data: file.data) {
                                    Image(nsImage: image).resizable().scaledToFill().frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 4))
                                } else { Image(systemName: "doc").foregroundStyle(.secondary) }
                                Text(file.name).font(.caption).lineLimit(1)
                                Button { coordinator.files.removeAll { $0.id == file.id } } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.borderless).help("Remove \(file.name)")
                            }.padding(.horizontal, 8).padding(.vertical, 4).background(.quaternary.opacity(0.6), in: Capsule())
                        }
                    }
                }
            }
            ChatInput(text: $coordinator.draft, focused: $focused, placeholder: running ? "Steer the current reply" : "Ask anything",
                      canSend: canSend && hasText, send: { coordinator.send(steer: running) },
                      cancelEdit: running ? { coordinator.stop() } : nil,
                      queue: running ? { coordinator.queue() } : nil, pasteAttachments: pasteAttachments, handleKey: suggestionKey)
                .popover(isPresented: Binding(get: { showingSuggestions }, set: { if !$0 { dismissedDraft = coordinator.draft } }), arrowEdge: .bottom) {
                    suggestionList
                }
            HStack {
                Button(action: chooseFiles) { Image(systemName: "paperclip") }.buttonStyle(.borderless).help("Attach Files")
                    .disabled(!canSend)
                Menu {
                    ForEach(ChatContext.allCases) { context in
                        Button(context.title, systemImage: context.symbol) { coordinator.addContext { try await ContextGatherer.gather(context) } }
                    }
                } label: {
                    if coordinator.gatheringContext { ProgressView().controlSize(.mini) } else { Image(systemName: "at") }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Add Context").disabled(!canSend)
                if running {
                    Button("Steer") { coordinator.send(steer: true) }
                        .disabled(!canSend || !hasText || !coordinator.files.isEmpty)
                        .help("Send a direction to the running session (↵)")
                    Menu {
                        Button("Queue") { coordinator.queue() }.keyboardShortcut(.return, modifiers: .option)
                    } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Queue prompt (⌥↵)")
                    .disabled(!canSend || !hasText)
                }
                Spacer()
                if running {
                    Button(action: coordinator.stop) {
                        Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white).frame(width: 24, height: 24).background(Color.accentColor, in: Circle())
                    }.buttonStyle(.plain).help("Stop (⌘. or Esc)")
                } else {
                    Button { coordinator.send() } label: {
                        Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(canSend && hasText ? Color.white : Color.secondary)
                            .frame(width: 24, height: 24)
                            .background(canSend && hasText ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Circle())
                    }.buttonStyle(.plain).disabled(!canSend || !hasText).help("Send (↵) · New line (⇧↵)")
                }
            }
            .font(.system(size: 13))
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
        .background(.background.opacity(0.7), in: shape)
        .overlay { shape.strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor), lineWidth: focused ? 1.5 : 1) }
        .contentShape(shape).onTapGesture { focused = true }
        .frame(maxWidth: 760).padding(.horizontal, 24).padding(.bottom, 16).padding(.top, 8)
        .frame(maxWidth: .infinity)
    }

    private var suggestionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                    HStack {
                        Button { insert(suggestion) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("/\(suggestion.name)").fontWeight(.medium)
                                if let description = suggestion.description, !description.isEmpty {
                                    Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if suggestion.skillName != nil {
                            Button("View Skill", systemImage: "info.circle") { viewingSkill = suggestion; dismissedDraft = coordinator.draft }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }.padding(6).background(index == selectedSuggestion ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
                }
            }.padding(6)
        }.frame(width: 350).frame(maxHeight: 280)
    }

    private func suggestionKey(_ key: UInt16) -> Bool {
        guard showingSuggestions else { return false }
        switch key {
        case 125: selectedSuggestion = (selectedSuggestion + 1) % suggestions.count
        case 126: selectedSuggestion = (selectedSuggestion + suggestions.count - 1) % suggestions.count
        case 36, 76: insert(suggestions[min(selectedSuggestion, suggestions.count - 1)])
        case 53: dismissedDraft = coordinator.draft
        default: return false
        }
        return true
    }

    private func insert(_ suggestion: HermesSuggestion) {
        coordinator.draft = "/\(suggestion.name) "
        focused = true
    }

    private var sessionBar: some View {
        HStack(spacing: 6) {
            Circle().fill(remote.state == .connected ? Color.green : (remote.state == .connecting || remote.state == .reconnecting ? Color.orange : Color.gray))
                .frame(width: 7, height: 7).help(connectionLabel)
            Text(remote.reducer?.model ?? "Model unavailable").lineLimit(1)
            if let effort = remote.reducer?.reasoningEffort { Text(effort).foregroundStyle(.secondary).lineLimit(1) }
            Text(coordinator.selectedProfile ?? remote.defaultProfile).foregroundStyle(.secondary).lineLimit(1)
            if let folder = selectedRow?.project ?? remote.reducer?.cwd.map({ URL(fileURLWithPath: $0).lastPathComponent }) ?? selectedRow?.workspace.map({ URL(fileURLWithPath: $0).lastPathComponent }) {
                Text(folder).foregroundStyle(.secondary).lineLimit(1)
            }
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 2)
                if let fraction = remote.usage?.fraction {
                    Circle().trim(from: 0, to: min(1, max(0, fraction))).stroke(Color.accentColor, lineWidth: 2).rotationEffect(.degrees(-90))
                }
            }.frame(width: 14, height: 14).accessibilityLabel("Context usage")
        }.font(.caption).frame(maxWidth: 400)
    }

    private var connectionLabel: String {
        switch remote.state {
        case .connected: "Connected"
        case .connecting, .reconnecting: "Reconnecting"
        case .closed, .failed: "Offline"
        }
    }

    private var sessionDetails: some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 7) {
            detail("Connection", connectionLabel)
            GridRow {
                Text("Model").foregroundStyle(.secondary)
                if remote.modelOptions.isEmpty {
                    Text(remote.reducer?.model ?? "Unavailable")
                } else {
                    Menu(remote.reducer?.model ?? "Select Model") {
                        ForEach(remote.modelOptions, id: \.identity) { option in
                            Button("\(option.id) · \(option.provider)") { coordinator.setModel(option) }
                        }
                    }.disabled(remote.state != .connected || coordinator.changingSettings)
                }
            }
            GridRow {
                Text("Reasoning").foregroundStyle(.secondary)
                if let current = activeModel, current.allowsReasoning {
                    Menu(remote.reducer?.reasoningEffort ?? "Select Effort") {
                        ForEach(["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"].filter { $0 != "none" || current.canDisableReasoning }, id: \.self) { effort in
                            Button(effort.capitalized) { coordinator.setReasoning(effort) }
                        }
                    }.disabled(remote.state != .connected || coordinator.changingSettings)
                } else { Text(remote.reducer?.reasoningEffort ?? "Unavailable") }
            }
            detail("Profile", coordinator.selectedProfile ?? remote.defaultProfile)
            detail("Project", selectedRow?.project ?? "None")
            detail("Folder", remote.reducer?.cwd ?? selectedRow?.workspace ?? "Unavailable")
            detail("Context", [remote.usage?.contextUsed, remote.usage?.contextMax].map { $0.map { $0.formatted() } ?? "—" }.joined(separator: " / "))
            detail("Input tokens", remote.usage?.input.map { $0.formatted() } ?? "—")
            detail("Output tokens", remote.usage?.output.map { $0.formatted() } ?? "—")
        }.font(.callout).padding(14).frame(minWidth: 260)
    }

    private var activeModel: HermesModelOption? {
        remote.modelOptions.first { $0.id == remote.reducer?.model && $0.provider == remote.reducer?.provider }
    }

    private func detail(_ name: String, _ value: String) -> some View {
        GridRow { Text(name).foregroundStyle(.secondary); Text(value).textSelection(.enabled) }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        if panel.runModal() == .OK { addURLs(panel.urls) }
    }

    private func addURLs(_ urls: [URL]) {
        guard coordinator.selectedID != nil else { return }
        let owner = coordinator.selectionGeneration
        coordinator.readingFiles += 1
        Task {
            defer { if coordinator.selectionGeneration == owner { coordinator.readingFiles -= 1 } }
            do {
                let incoming = try await Task.detached {
                    try urls.map { url -> (data: Data, name: String) in
                        let accessing = url.startAccessingSecurityScopedResource()
                        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                        guard size <= HermesDraftFile.maxFile else { throw HermesDraftFile.FileError.limit }
                        return (try Data(contentsOf: url), url.lastPathComponent)
                    }
                }.value
                guard coordinator.selectionGeneration == owner else { return }
                coordinator.addFiles(incoming)
            } catch { if coordinator.selectionGeneration == owner { coordinator.contextNotice = error.localizedDescription } }
        }
    }

    private func pasteAttachments() -> Bool {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            addURLs(urls); return true
        }
        if let data = board.data(forType: .png) {
            coordinator.addFiles([(data, "Pasted image.png")]); return true
        }
        if let data = board.data(forType: .tiff), let image = NSBitmapImageRep(data: data),
           let png = image.representation(using: .png, properties: [:]) {
            coordinator.addFiles([(png, "Pasted image.png")]); return true
        }
        return false
    }
}

private struct HermesSkillSheet: View {
    let remote: HermesSessionController
    let skill: HermesSuggestion
    @Environment(\.dismiss) private var dismiss
    @State private var content: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(skill.skillName ?? skill.name).font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let description = skill.description { Text(description).foregroundStyle(.secondary) }
            Divider()
            if let content {
                ScrollView { MarkdownView(text: content).frame(maxWidth: .infinity, alignment: .leading) }
            } else if let error { ContentUnavailableView("Skill unavailable", systemImage: "exclamationmark.triangle", description: Text(error)) }
            else { ProgressView("Loading skill…").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .padding(20).frame(minWidth: 480, minHeight: 360)
        .task {
            do { content = try await remote.skillContent(skill.skillName ?? skill.name) }
            catch { self.error = HermesChatError.message(error) }
        }
    }
}

private struct HermesMemorySheet: View {
    let remote: HermesSessionController
    @Environment(\.dismiss) private var dismiss
    @State private var memory: HermesServerMemory?
    @State private var agent = ""
    @State private var user = ""
    @State private var section: HermesMemorySection = .memory
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?

    private var draft: Binding<String> { section == .memory ? $agent : $user }
    private var limit: Int? { section == .memory ? memory?.agentLimit : memory?.userLimit }
    private var count: Int { draft.wrappedValue.unicodeScalars.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Hermes memory (on your server)").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Separate from Nemo's local memory. This editor uses the Dashboard's active profile.")
                .font(.callout).foregroundStyle(.secondary)
            if let memory {
                Picker("Memory", selection: $section) {
                    Text("Agent memory").tag(HermesMemorySection.memory)
                    Text("User memory").tag(HermesMemorySection.user)
                }.pickerStyle(.segmented)
                TextEditor(text: draft).font(.system(.body, design: .monospaced))
                    .border(Color(nsColor: .separatorColor))
                HStack {
                    Text(limit.map { "\(count.formatted()) / \($0.formatted()) characters" } ?? "\(count.formatted()) characters · Server limit not provided")
                        .font(.caption).foregroundStyle(limit.map { count > $0 } == true ? Color.red : Color.secondary)
                    Spacer()
                    Button("Save") {
                        let target = section, content = draft.wrappedValue
                        Task { await save(memory, section: target, content: content) }
                    }
                        .buttonStyle(.borderedProminent).disabled(saving || !memory.permits(draft.wrappedValue, section: section))
                }
            } else if loading {
                ProgressView("Loading memory…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Memory unavailable", systemImage: "brain", description: Text(error ?? "This server does not provide editable memory through this connection."))
                Button("Try Again") { Task { await load() } }
            }
            if memory != nil, let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(20).frame(minWidth: 520, minHeight: 400)
        .task { await load() }
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            let loaded = try await remote.loadMemory()
            memory = loaded; agent = loaded.agent; user = loaded.user
        } catch {
            self.error = "This server does not provide editable memory through this connection. Check the Dashboard or try again."
        }
    }

    private func save(_ memory: HermesServerMemory, section: HermesMemorySection, content: String) async {
        saving = true; error = nil
        defer { saving = false }
        do {
            try await remote.saveMemory(section: section, content: content, memory: memory)
        } catch {
            self.error = error is HermesMemoryLimitError ? error.localizedDescription : "Could not save memory. Check the server's character limit and try again."
        }
    }
}

private struct HermesTranscriptGroup: Identifiable {
    let items: [HermesTranscriptEvent]
    var id: String { items[0].id }
    static func make(_ items: [HermesTranscriptEvent]) -> [Self] {
        var groups: [Self] = []
        for item in items {
            if case .tool = item.kind, let last = groups.last, case .tool = last.items[0].kind {
                groups[groups.count - 1] = Self(items: last.items + [item])
            } else { groups.append(Self(items: [item])) }
        }
        return groups
    }
}

private struct HermesTranscript: View {
    let coordinator: HermesChatCoordinator
    let items: [HermesTranscriptEvent]
    let running: Bool
    let generatingTool: Bool
    let hasPendingRequest: Bool
    @State private var following = true
    @State private var nearBottom = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(HermesTranscriptGroup.make(items)) { group in
                        if case .tool = group.items[0].kind {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(group.items) { item in
                                    if case .tool(let tool) = item.kind { HermesToolRow(tool: tool) }
                                }
                            }
                        } else { row(group.items[0]) }
                    }
                    if hasPendingRequest {
                        Label("Waiting for a response on the Hermes server", systemImage: "hand.raised")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if running && (generatingTool || !hasLiveActivity) {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text(generatingTool ? "Preparing tool…" : "Working…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .font(.system(size: 13.5)).frame(maxWidth: 760)
                .padding(.horizontal, 24).padding(.vertical, 20).frame(maxWidth: .infinity)
                .background(HermesScrollObserver { distance, user in
                    nearBottom = HermesScrollPolicy.nearBottom(distance: distance)
                    following = HermesScrollPolicy.following(current: following, distance: distance, userScrolled: user)
                })
            }
            .overlay(alignment: .bottom) {
                if !nearBottom && !following {
                    Button("Jump to latest", systemImage: "arrow.down") {
                        following = true; nearBottom = true
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small).padding(.bottom, 10)
                }
            }
            .onChange(of: items) { if following { proxy.scrollTo("end", anchor: .bottom) } }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var hasLiveActivity: Bool {
        guard let last = items.last else { return false }
        switch last.kind {
        case .assistant(_, let streaming): return streaming
        case .reasoning: return last.endedAt == nil && last.startedAt != nil
        case .tool(let tool): return tool.state == .running
        default: return false
        }
    }

    @ViewBuilder private func row(_ item: HermesTranscriptEvent) -> some View {
        switch item.kind {
        case .user(let text):
            Text(text).textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 60)
        case .assistant(let text, _): MarkdownView(text: text)
        case .reasoning(let text): HermesThinkingRow(text: text, started: item.startedAt, ended: item.endedAt)
        case .turn(.interrupted): Label("Interrupted", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary)
        case .turn(.error(let message)):
            Label(message ?? "The reply ended with an error.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
        case .approval(let request): HermesApprovalCard(request: request, coordinator: coordinator)
        case .clarify(let request): HermesClarifyCard(request: request, coordinator: coordinator)
        case .turn(.finished), .tool: EmptyView()
        }
    }
}

private struct HermesApprovalCard: View {
    let request: HermesTranscriptEvent.Request
    let coordinator: HermesChatCoordinator
    @FocusState private var cardFocused: Bool

    private var choices: [HermesCall.ApprovalChoice] {
        let payload = request.payload
        let available: Set<String>
        if let offered = payload.fields?["choices"] {
            available = Set((offered.list ?? []).compactMap(\.text)).union(["deny"])
        } else {
            var names: Set<String> = ["once", "deny"]
            if payload["smart_denied"].flag != true, payload["allow_session"].flag != false {
                names.insert("session")
                if payload["allow_permanent"].flag != false { names.insert("always") }
            }
            available = names
        }
        return [HermesCall.ApprovalChoice.once, .session, .always, .deny].filter { available.contains($0.rawValue) }
    }

    var body: some View {
        if request.settled {
            Label(outcome, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                Label("Approval required", systemImage: "hand.raised.fill").fontWeight(.semibold).foregroundStyle(.orange)
                Text(request.payload["description"].text ?? "The agent wants to run an action on the Hermes server. Review it before allowing.")
                    .fixedSize(horizontal: false, vertical: true)
                if let command = request.payload["command"].text ?? request.payload["tool_name"].text, !command.isEmpty {
                    Text(command).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                }
                Text("Allowing may make changes on the server. Session and always permissions can allow similar actions later.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    ForEach(choices, id: \.rawValue) { choice in
                        Button(label(choice)) { coordinator.answerApproval(request.id, choice: choice) }
                            .disabled(coordinator.remote.state != .connected || coordinator.answering.contains(request.id))
                    }
                }.controlSize(.small)
            }
            .padding(12).background(.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.orange.opacity(0.25)))
            .focusable().focused($cardFocused)
            .onKeyPress(.return) {
                guard cardFocused, coordinator.remote.state == .connected, !coordinator.answering.contains(request.id) else { return .ignored }
                coordinator.answerApproval(request.id, choice: .deny)
                return .handled
            }
        }
    }

    private var outcome: String {
        switch request.outcome {
        case "once": "Allowed once"
        case "session": "Allowed for this session"
        case "always": "Always allowed"
        case "deny": "Denied"
        default: "Approval resolved on the server"
        }
    }

    private func label(_ choice: HermesCall.ApprovalChoice) -> String {
        switch choice {
        case .once: "Allow once"
        case .session: "Allow for this session"
        case .always: "Always allow"
        case .deny: "Deny"
        }
    }
}

private struct HermesClarifyCard: View {
    struct Question: Identifiable {
        let id: String
        let wireID: String?
        let text: String
        let choices: [String]
        let multiple: Bool
        let locked: String?
    }
    let request: HermesTranscriptEvent.Request
    let coordinator: HermesChatCoordinator
    @State private var answers: [String: String] = [:]
    @FocusState private var cardFocused: Bool

    private var questions: [Question] {
        let payload = request.payload
        if let rows = payload["questions"].list, !rows.isEmpty {
            return rows.compactMap { row in
                guard let id = row["qid"].text ?? row["id"].text, let text = row["question"].text else { return nil }
                return Question(id: id, wireID: id, text: text, choices: (row["choices"].list ?? []).compactMap(\.text),
                                multiple: row["multi_select"].flag == true, locked: payload["answers"][id].text)
            }
        }
        return [Question(id: "single", wireID: nil, text: payload["question"].text ?? "The agent needs more information.",
                         choices: (payload["choices"].list ?? payload["choices_offered"].list ?? []).compactMap(\.text),
                         multiple: payload["multi_select"].flag == true, locked: nil)]
    }

    var body: some View {
        if request.settled {
            Label(request.outcome.map { "Answered: \(readableAnswer($0))" } ?? "Question resolved on the server", systemImage: "checkmark.circle")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                Label("Input needed", systemImage: "questionmark.circle").fontWeight(.semibold)
                ForEach(questions) { question in
                    if let locked = question.locked {
                        Text("\(question.text) — \(locked)").foregroundStyle(.secondary)
                    } else {
                        HermesQuestionEditor(question: question, answer: Binding(get: { answers[question.id] ?? "" },
                                                                                 set: { answers[question.id] = $0 }))
                    }
                }
                HStack {
                    Spacer()
                    Button("Submit") { submit() }.buttonStyle(.borderedProminent).disabled(!canSubmit)
                }.controlSize(.small)
            }.padding(12).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                .focusable().focused($cardFocused)
                .onKeyPress(.return) {
                    guard cardFocused, canSubmit else { return .ignored }
                    submit(); return .handled
                }
                .onSubmit { if canSubmit { submit() } }
        }
    }

    private var canSubmit: Bool {
        coordinator.remote.state == .connected && !coordinator.answering.contains(request.id) && !questions.isEmpty &&
        !questions.contains { $0.locked == nil && (answers[$0.id] ?? "").isEmpty }
    }

    private func readableAnswer(_ answer: String) -> String {
        guard let data = answer.data(using: .utf8), let choices = try? JSONDecoder().decode([String].self, from: data) else { return answer }
        return choices.joined(separator: ", ")
    }

    private func submit() {
        let outstanding = questions.filter { $0.locked == nil }
        if outstanding.first?.wireID == nil, let question = outstanding.first {
            coordinator.answerClarification(request.id, answer: answers[question.id] ?? "")
        } else {
            coordinator.answerQuestions(request.id, answers: outstanding.compactMap { question in
                question.wireID.map { (id: $0, answer: answers[question.id] ?? "") }
            })
        }
    }
}

private struct HermesQuestionEditor: View {
    let question: HermesClarifyCard.Question
    @Binding var answer: String
    @State private var selected: Set<String> = []
    @State private var other = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(question.text).textSelection(.enabled)
            ForEach(question.choices, id: \.self) { choice in
                Button {
                    if question.multiple {
                        if selected.contains(choice) { selected.remove(choice) } else { selected.insert(choice) }
                    } else { selected = [choice]; other = "" }
                    updateAnswer()
                } label: {
                    Label(choice, systemImage: question.multiple ? (selected.contains(choice) ? "checkmark.square.fill" : "square")
                          : (selected.contains(choice) ? "largecircle.fill.circle" : "circle"))
                }.buttonStyle(.plain)
            }
            TextField(question.choices.isEmpty ? "Your answer" : "Other…", text: $other)
                .textFieldStyle(.roundedBorder)
                .onChange(of: other) {
                    if !question.multiple && !other.isEmpty { selected.removeAll() }
                    updateAnswer()
                }
        }
    }

    private func updateAnswer() {
        let custom = other.trimmingCharacters(in: .whitespacesAndNewlines)
        let values = question.choices.filter { selected.contains($0) } + (custom.isEmpty ? [] : [custom])
        if question.multiple, !values.isEmpty, let data = try? JSONEncoder().encode(values) {
            answer = String(decoding: data, as: UTF8.self)
        } else { answer = values.first ?? "" }
    }
}

private struct HermesThinkingRow: View {
    let text: String
    let started: Date?
    let ended: Date?
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(text).textSelection(.enabled).foregroundStyle(.secondary).padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                Label("Thinking", systemImage: "brain")
                if let started {
                    if let ended { Text("\(max(0, Int(ended.timeIntervalSince(started))))s") }
                    else { Text(started, style: .timer).monospacedDigit() }
                }
                if ended == nil, started != nil, !expanded {
                    Text(text.split(whereSeparator: \.isNewline).last.map(String.init) ?? text).lineLimit(1)
                }
            }.foregroundStyle(.secondary)
        }
        .font(.caption)
    }
}

private struct HermesToolRow: View {
    let tool: HermesTranscriptEvent.Tool
    @State private var expanded = false
    private var output: String? {
        if let text = tool.output.text { return text }
        guard tool.output != .null, let data = try? JSONEncoder().encode(tool.output) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { if output != nil { expanded.toggle() } } label: {
                HStack(spacing: 7) {
                    status.frame(width: 14)
                    Text(tool.name ?? "Tool").fontWeight(.medium)
                    if let args = tool.argumentsSummary { Text(args).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    Spacer(minLength: 0)
                    if output != nil { Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9)) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded, let output {
                ScrollView { Text(output).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 180)
            }
        }
        .font(.system(size: 12.5)).padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
    @ViewBuilder private var status: some View {
        switch tool.state {
        case .running: ProgressView().controlSize(.mini).help("Running")
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Succeeded")
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).help("Failed")
        case .completed: Image(systemName: "checkmark.circle").foregroundStyle(.secondary).help("Completed")
        }
    }
}

/// Observe AppKit scroll gestures separately from content reflow, so streaming cannot steal scrollback.
private struct HermesScrollObserver: NSViewRepresentable {
    let changed: (Double, Bool) -> Void
    func makeNSView(context: Context) -> ObserverView { let view = ObserverView(); view.changed = changed; return view }
    func updateNSView(_ view: ObserverView, context: Context) { view.changed = changed; view.attach() }
    static func dismantleNSView(_ view: ObserverView, coordinator: ()) { view.detach() }

    final class ObserverView: NSView {
        var changed: ((Double, Bool) -> Void)?
        weak var scroll: NSScrollView?
        var liveScroll = false
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); attach() }
        func attach() {
            guard let scroll = enclosingScrollView, self.scroll !== scroll else { return }
            detach(); self.scroll = scroll
            scroll.contentView.postsBoundsChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            center.addObserver(self, selector: #selector(started), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            center.addObserver(self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }
        func detach() { NotificationCenter.default.removeObserver(self); scroll = nil }
        @objc private func started() { liveScroll = true }
        @objc private func ended() { report(user: true); liveScroll = false }
        @objc private func boundsChanged() {
            let type = NSApp.currentEvent?.type
            let keyboardInTranscript = type == .keyDown && (window?.firstResponder as? NSView).map { view in
                scroll.map { view === $0 || view.isDescendant(of: $0) } ?? false
            } == true
            report(user: liveScroll || type == .scrollWheel || type == .leftMouseDragged || keyboardInTranscript)
        }
        private func report(user: Bool) {
            guard let scroll, let document = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            let distance = document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY
            let callback = changed
            Task { @MainActor in callback?(Double(max(0, distance)), user) }
        }
    }
}
