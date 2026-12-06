import AppKit
import KeyboardShortcuts
import NemoAgent
import NemoAI
import NemoCore
import SwiftUI

struct AISettingsView: View {
    @State private var settings = AISettings.shared
    @State private var selection: String?

    var body: some View {
        SettingsForm(pane: .ai) {
            modelsSection
            providersSection
            if let id = selection, let index = settings.configuration.providers.firstIndex(where: { $0.id == id }) {
                ProviderEditor(provider: $settings.configuration.providers[index], settings: settings)
                    .id(id)
            }

            HermesServerSection()

            AICommandsSection(settings: settings)
            AgentToolsSection(settings: settings)
            MemorySection(settings: settings)
            MacContextSection(settings: settings)
            Section {
                EmptyView()
            } footer: {
                SettingsFooter("Requests go straight from this Mac to the provider you choose; Nemo runs no server and keeps no telemetry. API keys are stored in the Keychain. Agent gateways run their own tools remotely, so prompts and attachments are sent to that endpoint. Claude, OpenAI and GitHub Copilot subscriptions sign in through their official CLIs, so Nemo never sees your account tokens.")
            }
        }
        .onAppear {
            if selection == nil { selection = settings.configuration.providers.first?.id }
        }
    }

    // MARK: Models

    private var modelsSection: some View {
        Section {
            if settings.configuration.allModels.isEmpty {
                Text("Add a provider below to choose a model.").foregroundStyle(.secondary)
            } else {
                Picker("Default model", selection: modelBinding(\.defaultModel)) {
                    modelOptions
                }
                Picker("Fast model", selection: modelBinding(\.fastModel)) {
                    Text("Same as default").tag(String?.none)
                    Divider()
                    modelOptions
                }
            }
            LabeledContent("AI at cursor") {
                KeyboardShortcuts.Recorder(for: .aiAtCursor)
            }
            LabeledContent("Open AI Chat") {
                KeyboardShortcuts.Recorder(for: .openChat)
            }
        } header: {
            Text("Models")
        } footer: {
            SettingsFooter("The default model answers Quick AI, new chats and AI at the cursor. The fast model handles small jobs like naming chats. AI at the cursor opens a prompt next to the text cursor in any app; ↵ inserts the answer or replaces the selection. Open AI Chat brings the chat window forward from anywhere (⌘J does the same in the launcher). Type /model in Ask AI to switch the default model.")
        }
    }

    @ViewBuilder
    private var modelOptions: some View {
        ForEach(settings.configuration.providers) { provider in
            Section(provider.name) {
                ForEach(provider.models, id: \.self) { model in
                    Text(model).tag(String?.some(AIModelRef(providerID: provider.id, modelID: model).storageKey))
                }
            }
        }
    }

    private func modelBinding(_ keyPath: WritableKeyPath<AIConfiguration, AIModelRef?>) -> Binding<String?> {
        Binding {
            settings.configuration[keyPath: keyPath]?.storageKey
        } set: { value in
            settings.configuration[keyPath: keyPath] = value.flatMap(AIModelRef.init(storageKey:))
        }
    }

    // MARK: Providers

    private var providersSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Providers")
                    Spacer()
                    Menu("Add Provider") {
                        ForEach(AIProviderKind.allCases, id: \.self) { kind in
                            Button {
                                add(kind)
                            } label: {
                                Label(kind.displayName, systemImage: kind.symbolName)
                            }
                        }
                    }
                    .fixedSize()
                    .controlSize(.small)
                    Button("Remove") {
                        guard let id = selection else { return }
                        settings.clearCredentials(for: id)
                        settings.configuration.removeProvider(id: id)
                        selection = settings.configuration.providers.first?.id
                    }
                    .controlSize(.small)
                    .disabled(selection == nil)
                }
                VStack(spacing: 0) {
                    if settings.configuration.providers.isEmpty {
                        Text("No providers yet")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        ForEach(settings.configuration.providers) { provider in
                            if provider.id != settings.configuration.providers.first?.id {
                                Divider()
                            }
                            Button {
                                selection = provider.id
                            } label: {
                                ProviderRow(provider: provider, settings: settings)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(selection == provider.id ? Color.accentColor.opacity(0.12) : Color.clear)
                        }
                    }
                }
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(.quaternary, lineWidth: 1)
                }
            }
        } footer: {
            SettingsFooter("Connect Hermes Agent Gateway or another OpenAI-compatible agent endpoint, use a hosted model provider, run models locally with Ollama or LM Studio, use Apple Intelligence on-device, or link a Claude, ChatGPT or GitHub Copilot subscription.")
        }
    }

    private func add(_ kind: AIProviderKind) {
        let existing = settings.configuration.providers.filter { $0.kind == kind }.count
        let name = existing == 0 ? kind.displayName : "\(kind.displayName) \(existing + 1)"
        let provider = AIProviderConfig(kind: kind, name: name)
        settings.configuration.add(provider)
        selection = provider.id
    }
}

private struct ProviderRow: View {
    let provider: AIProviderConfig
    let settings: AISettings

    var body: some View {
        HStack {
            Image(systemName: provider.kind.symbolName)
                .frame(width: 20)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(provider.name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if provider.kind.requiresAPIKey && !settings.hasKey(for: provider) {
                Text("Needs key").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var detail: String {
        let count = provider.models.count
        let models = count == 1 ? "1 model" : "\(count) models"
        let identity = provider.name == provider.kind.displayName ? "" : "\(provider.kind.displayName) · "
        let mode = provider.usesRemoteAgent ? "remote agent · " : ""
        return "\(identity)\(mode)\(models)"
    }
}

// MARK: - Provider editor

private struct ProviderEditor: View {
    @Binding var provider: AIProviderConfig
    let settings: AISettings

    @State private var apiKey = ""
    @State private var newModel = ""
    @State private var available: [AIModelInfo] = []
    @State private var status: Status = .idle
    @State private var modelSelection: String?

    enum Status: Equatable {
        case idle, working(String), success(String), failure(String)
    }

    var body: some View {
        Section {
            TextField("Name", text: $provider.name)
            if provider.kind.hasEditableBaseURL {
                TextField("Base URL", text: $provider.baseURL, prompt: Text(provider.kind.defaultBaseURL))
                if provider.resolvedBaseURL?.scheme?.lowercased() == "http" {
                    Text("HTTP does not encrypt your API key or conversations. Use a trusted network or HTTPS.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            if provider.kind.usesAPIKey {
                SecureField(provider.kind.requiresAPIKey ? "API key" : "API key (optional)", text: $apiKey)
                    .onChange(of: apiKey) {
                        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        settings.setAPIKey(trimmed.isEmpty ? nil : trimmed, for: provider.id)
                    }
                if let url = provider.kind.keyURL {
                    Link("Get a \(provider.kind.displayName) API key…", destination: url).font(.caption)
                }
            }
            if provider.kind == .openAICompatible {
                Toggle("Server runs its own agent tools", isOn: Binding(
                    get: { provider.usesRemoteAgent },
                    set: { provider.runsAgentRemotely = $0 }
                ))
            } else if provider.kind == .hermesAgent {
                Label("Hermes runs its own agent tools on the remote machine", systemImage: "network")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Models are fetched from this gateway. Nemo does not provide a built-in Hermes model catalog.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("For API-key access, use the Hermes API server's /v1 URL and API_SERVER_KEY, not the dashboard URL or a model-provider key. A configured API key is used alone; no web login is needed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if provider.kind == .nousResearch {
                Label("Hosted Nous API — not the Hermes Agent Gateway", systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let cli = SubscriptionCLI(kind: provider.kind) {
                SubscriptionCLIStatusView(provider: $provider, cli: cli).id(provider.kind)
            }
            if provider.kind == .appleOnDevice { appleStatus }
        } header: {
            Text(provider.name.isEmpty ? provider.kind.displayName : provider.name)
        }
        Section {
            modelsList
            if !provider.usesRemoteAgent {
                HStack {
                    TextField("Add model", text: $newModel, prompt: Text("Model ID"))
                        .labelsHidden()
                        .onSubmit(addTypedModel)
                    Button("Add", action: addTypedModel)
                        .disabled(newModel.trimmingCharacters(in: .whitespaces).isEmpty)
                    if !available.isEmpty {
                        Menu("Available") {
                            ForEach(available.filter { !provider.models.contains($0.id) }) { model in
                                Button(model.displayName) { provider.models.append(model.id) }
                            }
                        }
                        .fixedSize()
                    }
                }
            }
            HStack {
                Button("Fetch Models", action: fetchModels)
                Button("Test Connection", action: test)
                Spacer()
                statusView
            }
            .disabled(isWorking)
        } header: {
            Text("Models")
        } footer: {
            SettingsFooter(provider.usesRemoteAgent
                ? "Nemo sends only the conversation. The server owns tool execution and approvals, and Nemo's Mac tools remain disabled for this provider. Fetch Models replaces Nemo's list with the models reported by this exact gateway; Test Connection sends a one-word prompt."
                : "Fetch Models asks the provider which models your account can use. Test Connection sends a one-word prompt to the first model.")
        }
        .onAppear {
            apiKey = settings.keyStore.key(for: provider.id) ?? ""
            if provider.usesRemoteAgent {
                fetchModels()
            }
        }
    }

    private var modelsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                if provider.models.isEmpty {
                    Text(provider.usesRemoteAgent
                        ? (isWorking ? "Fetching the gateway's models…" : "No models fetched yet")
                        : "No models configured")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                } else {
                    ForEach(provider.models, id: \.self) { model in
                        if model != provider.models.first {
                            Divider()
                        }
                        Button {
                            modelSelection = model
                        } label: {
                            HStack {
                                Text(model).font(.system(.body, design: .monospaced))
                                Spacer()
                                if settings.configuration.defaultModel == AIModelRef(providerID: provider.id, modelID: model) {
                                    Text("Default").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(modelSelection == model ? Color.accentColor.opacity(0.12) : Color.clear)
                    }
                }
            }
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.quaternary, lineWidth: 1)
            }
            HStack {
                Button("Make Default") {
                    guard let modelSelection else { return }
                    settings.configuration.defaultModel = AIModelRef(providerID: provider.id, modelID: modelSelection)
                }
                if !provider.usesRemoteAgent {
                    Button("Move Up") { moveSelectedModel(by: -1) }
                    Button("Move Down") { moveSelectedModel(by: 1) }
                    Button("Remove Model") {
                        provider.models.removeAll { $0 == modelSelection }
                        modelSelection = nil
                    }
                    Button("Reset to Suggested") { provider.models = provider.kind.suggestedModels }
                }
            }
            .controlSize(.small)
            .disabled(modelSelection == nil && (provider.usesRemoteAgent || provider.models == provider.kind.suggestedModels))
        }
    }

    private func moveSelectedModel(by offset: Int) {
        guard let modelSelection,
              let current = provider.models.firstIndex(of: modelSelection) else { return }
        let destination = current + offset
        guard provider.models.indices.contains(destination) else { return }
        provider.models.move(fromOffsets: IndexSet(integer: current),
                             toOffset: destination > current ? destination + 1 : destination)
    }

    @ViewBuilder
    private var statusView: some View {
        switch status {
        case .idle: EmptyView()
        case .working(let text):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(text).foregroundStyle(.secondary)
            }
        case .success(let text):
            Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failure(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .lineLimit(2)
                .help(text)
        }
    }

    @ViewBuilder
    private var appleStatus: some View {
        if let reason = AppleOnDevice.unavailableReason {
            Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else {
            Label("Apple Intelligence is ready. Prompts never leave this Mac.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        }
    }

    private var isWorking: Bool {
        if case .working = status { true } else { false }
    }

    private func addTypedModel() {
        let model = newModel.trimmingCharacters(in: .whitespaces)
        guard !model.isEmpty, !provider.models.contains(model) else { return }
        provider.models.append(model)
        newModel = ""
    }

    private func connectionErrorMessage(_ error: Error) -> String {
        if let network = error as? URLError, network.code == .cannotConnectToHost {
            return "Could not connect. Check the URL and port, and ensure the server is listening on that network address."
        }
        if let aiError = error as? AIError, case .rateLimited(let message) = aiError, message.isEmpty {
            return "You've reached your plan's usage limit. Try again later."
        }
        return error.localizedDescription
    }

    private func fetchModels() {
        let config = provider
        status = .working("Fetching…")
        Task {
            do {
                let client = try AIClientFactory.make(config: config, keyStore: settings.keyStore)
                let models = try await client.listModels()
                guard let index = settings.configuration.providers.firstIndex(where: { $0.id == config.id }),
                      settings.configuration.providers[index] == config else {
                    status = .failure("Provider settings changed. Fetch models again.")
                    return
                }
                available = models.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
                if config.usesRemoteAgent {
                    settings.configuration.replaceModels(available.map(\.id), for: config.id)
                } else if settings.configuration.providers[index].models.isEmpty {
                    settings.configuration.providers[index].models = Array(available.prefix(5).map(\.id))
                }
                status = .success(models.isEmpty ? "No models found" : "\(models.count) models available")
            } catch {
                status = .failure(connectionErrorMessage(error))
            }
        }
    }

    private func test() {
        let config = provider
        status = .working(config.models.isEmpty ? "Fetching models and testing…" : "Testing \(config.models[0])…")
        Task {
            do {
                let client = try AIClientFactory.make(config: config, keyStore: settings.keyStore)
                let result = try await client.testConnection(model: config.models.first)
                guard let index = settings.configuration.providers.firstIndex(where: { $0.id == config.id }),
                      settings.configuration.providers[index] == config else {
                    status = .failure("Provider settings changed. Test the connection again.")
                    return
                }
                if let models = result.discoveredModels {
                    available = models
                    if config.usesRemoteAgent {
                        settings.configuration.replaceModels(models.map(\.id), for: config.id)
                    } else {
                        settings.configuration.providers[index].models = Array(models.prefix(5).map(\.id))
                    }
                }
                status = .success("Connected · “\(result.reply.prefix(24))”")
            } catch {
                status = .failure(connectionErrorMessage(error))
            }
        }
    }
}

// MARK: - Subscription CLIs

/// A CLI that signs in to a subscription on its own, so Nemo never handles the account token.
private struct SubscriptionCLI {
    let name: String
    let installURL: URL
    let signInTitle: String
    let caption: String?
    let locate: (String?) -> URL?
    let loginCommand: (URL) -> String
    var accountStatus: (@Sendable (URL) async -> String)?
    var afterSignIn: (@Sendable () async -> Void)?

    init?(kind: AIProviderKind) {
        switch kind {
        case .githubCopilot:
            name = "Copilot CLI"
            installURL = CopilotCLI.installURL
            signInTitle = "Sign In with GitHub…"
            caption = nil
            locate = { CopilotCLI.locate(override: $0) }
            loginCommand = { CopilotCLI.loginCommand(executable: $0) }
            afterSignIn = { await CopilotACPClient.resetConnections() }
        case .claudeSubscription:
            name = "Claude CLI"
            installURL = ClaudeCLI.installURL
            signInTitle = "Sign In with Claude…"
            caption = "Uses your Claude subscription through Claude Code. Nemo still runs its own Mac tools and approvals."
            locate = { ClaudeCLI.locate(override: $0) }
            loginCommand = { ClaudeCLI.loginCommand(executable: $0) }
            accountStatus = { executable in
                guard let status = await ClaudeCLI.checkAuthStatus(executable: executable), status.loggedIn else {
                    return "Not signed in"
                }
                return status.email ?? "Signed in"
            }
        case .openAISubscription:
            name = "Codex CLI"
            installURL = CodexCLI.installURL
            signInTitle = "Sign In with ChatGPT…"
            caption = "Uses your ChatGPT subscription through the OpenAI Codex CLI. Nemo still runs its own Mac tools and approvals."
            locate = { CodexCLI.locate(override: $0) }
            loginCommand = { CodexCLI.loginCommand(executable: $0) }
        default:
            return nil
        }
    }
}

private struct SubscriptionCLIStatusView: View {
    @Binding var provider: AIProviderConfig
    let cli: SubscriptionCLI
    @State private var executable: URL?
    @State private var pathOverride = ""
    @State private var account: String?

    var body: some View {
        Group {
            if let executable {
                LabeledContent(cli.name) {
                    Text((executable.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Account") {
                    if cli.accountStatus != nil {
                        Text(account ?? "Checking…")
                            .foregroundStyle(.secondary)
                    }
                    Button(cli.signInTitle) { signIn(executable) }
                }
            } else {
                LabeledContent("\(cli.name) not found") {
                    Link("Install…", destination: cli.installURL)
                    Button("Check Again", action: locate)
                }
            }
            TextField("CLI path (optional)", text: $pathOverride, prompt: Text("Auto-detect"))
                .onSubmit(applyOverride)
                .onChange(of: pathOverride) { applyOverride() }
            if let caption = cli.caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            pathOverride = provider.executablePath ?? ""
            locate()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAccount()
        }
    }

    private func signIn(_ executable: URL) {
        TerminalLauncher.run(command: cli.loginCommand(executable))
        if let afterSignIn = cli.afterSignIn { Task { await afterSignIn() } }
        refreshAccount()
    }

    private func applyOverride() {
        let trimmed = pathOverride.trimmingCharacters(in: .whitespaces)
        provider.executablePath = trimmed.isEmpty ? nil : (trimmed as NSString).expandingTildeInPath
        locate()
    }

    private func locate() {
        executable = cli.locate(provider.executablePath)
        refreshAccount()
    }

    private func refreshAccount() {
        guard let executable, let check = cli.accountStatus else { return }
        Task {
            let status = await check(executable)
            if self.executable == executable { account = status }
        }
    }
}

/// The agent's tool switch and the write tools the user chose to "Always Allow".
private struct AgentToolsSection: View {
    @Bindable var settings: AISettings
    @State private var allowed = AgentServices.policy.alwaysAllowed

    var body: some View {
        Section {
            Toggle("Let AI use tools on this Mac", isOn: $settings.configuration.toolsEnabled)
            if allowed.isEmpty {
                LabeledContent("Always allowed", value: "None")
            } else {
                ForEach(allowed, id: \.self) { name in
                    LabeledContent(AgentServices.registry[name]?.title ?? name) {
                        Button("Revoke") {
                            AgentServices.policy.revoke(name)
                            allowed = AgentServices.policy.alwaysAllowed
                        }
                    }
                }
                Button("Revoke All") {
                    AgentServices.policy.revokeAll()
                    allowed = AgentServices.policy.alwaysAllowed
                }
            }
            Button("Show Activity Log in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([AppPaths.agentAudit])
            }
            .disabled(!FileManager.default.fileExists(atPath: AppPaths.agentAudit.path))
        } header: {
            Text("Agent")
        } footer: {
            SettingsFooter("In Chat and Ask AI, models that support tools can read your calendar, reminders, files and clipboard, and can act on the Mac. Changes ask first unless you chose Always Allow; deleting, quitting apps and shell commands always ask. Every tool call is recorded in the activity log on this Mac.")
        }
        .onAppear { allowed = AgentServices.policy.alwaysAllowed }
    }
}

/// The facts the agent may use, which the user can add to, edit and delete. On by default.
private struct MemorySection: View {
    @Bindable var settings: AISettings
    @State private var items = AgentServices.memory.all()
    @State private var draft = ""
    @State private var error: String?
    @State private var confirmingClear = false
    @State private var personalizing = false

    var body: some View {
        Section {
            Toggle("Let AI remember facts about me", isOn: $settings.configuration.memoryEnabled)
            if settings.configuration.memoryEnabled {
                ForEach(items) { item in
                    MemoryRow(item: item, onSave: { text in
                        do { try AgentServices.memory.update(id: item.id, text: text); error = nil } catch { self.error = error.localizedDescription }
                        reload()
                    }, onDelete: {
                        AgentServices.memory.delete(id: item.id)
                        reload()
                    })
                }
                HStack {
                    TextField("Add a fact", text: $draft, prompt: Text("e.g. I prefer metric units"))
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let error {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
                Button("Learn About Me From This Mac…") { personalizing = true }
                    .sheet(isPresented: $personalizing) { PersonalizeSheet(onSave: reload) }
                if !items.isEmpty {
                    Button("Clear All…", role: .destructive) { confirmingClear = true }
                        .confirmationDialog("Delete all remembered facts?", isPresented: $confirmingClear) {
                            Button("Delete All", role: .destructive) {
                                AgentServices.memory.clear()
                                reload()
                            }
                        }
                }
            }
        } header: {
            Text("Memory")
        } footer: {
            SettingsFooter("When on, the facts below are added to Chat, Quick AI and scheduled tasks. With any model, say “remember that …”, “forget …” or “what do you know about me?”. The AI can also offer to save, change or forget a fact; that asks first, and scheduled tasks can't change memory unless you allow it for the task. Facts stay in a file on this Mac and are never synced or sent anywhere except to the model you are chatting with. Keep them short (\(MemoryStore.maxLength) characters, \(AgentServices.memory.maxItems) facts) and avoid passwords or other secrets.")
        }
        .onAppear(perform: reload)
    }

    private func add() {
        do {
            _ = try AgentServices.memory.add(draft, source: .user)
            draft = ""
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        reload()
    }

    private func reload() { items = AgentServices.memory.all() }
}

private struct MemoryRow: View {
    let item: MemoryItem
    let onSave: (String) -> Void
    let onDelete: () -> Void
    @State private var text: String

    init(item: MemoryItem, onSave: @escaping (String) -> Void, onDelete: @escaping () -> Void) {
        self.item = item
        self.onSave = onSave
        self.onDelete = onDelete
        _text = State(initialValue: item.text)
    }

    var body: some View {
        HStack {
            TextField("Fact", text: $text)
                .labelsHidden()
                .onSubmit { onSave(text) }
            if item.source == .assistant {
                Image(systemName: "sparkles").foregroundStyle(.secondary).help("Saved by the AI")
            } else if item.source == .mac {
                Image(systemName: "desktopcomputer").foregroundStyle(.secondary).help("Learned from this Mac")
            }
            Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Delete")
        }
    }
}
