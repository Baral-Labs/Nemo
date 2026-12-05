import NemoMCP
import SwiftUI

/// Settings › Connectors: MCP servers that lend the agent extra tools.
struct ConnectorsSettingsView: View {
    @State private var service = MCPService.shared
    @State private var selection: UUID?
    @State private var servers: [MCPServerConfig] = MCPService.shared.store.all()
    @State private var showingCatalog = false
    @State private var showingImport = false

    var body: some View {
        SettingsForm(pane: .connectors) {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Connectors")
                        Spacer()
                        Button("Add from Catalog…") { showingCatalog = true }.controlSize(.small)
                        Button("Import JSON…") { showingImport = true }.controlSize(.small)
                        Button("New Connector", action: add).controlSize(.small)
                        Button("Reconnect", action: reconnectSelected)
                            .controlSize(.small)
                            .disabled(selection == nil)
                        Button("Delete", action: deleteSelected)
                            .controlSize(.small)
                            .disabled(selection == nil)
                    }
                    List(servers, selection: $selection) { server in
                        ConnectorRow(server: server, status: status(for: server.id)) { enabled in
                            var updated = server
                            updated.isEnabled = enabled
                            save(updated)
                        }
                    }
                    .frame(height: 150)
                    .overlay {
                        if servers.isEmpty {
                            Text("No connectors yet").foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Model Context Protocol")
            } footer: {
                SettingsFooter("A connector is a program or web service that offers the AI agent extra tools, and sometimes resources and prompts. Nemo speaks the Model Context Protocol, so anything built for it works here. Add a ready-made one from the catalog, import a standard mcpServers JSON config, or set one up by hand. Remote connectors that need an account show “Needs sign-in”: Nemo signs you in through your browser and keeps the tokens in your Keychain.")
            }
            if let id = selection, let server = servers.first(where: { $0.id == id }) {
                ConnectorEditor(server: server, status: status(for: id), save: save)
                    .id(id)
                ConnectorTools(server: server, tools: service.descriptors(for: id), save: save)
                    .id(id)
            }
            Section {
                EmptyView()
            } footer: {
                SettingsFooter("Everything a connector returns is treated as untrusted text: its tools always ask before they run, and Nemo never trusts a server's own claim that a tool is read-only.")
            }
        }
        .sheet(isPresented: $showingCatalog) {
            ConnectorCatalogSheet(existing: servers) { added in
                reloadList()
                selection = added.id
            }
        }
        .sheet(isPresented: $showingImport) {
            ConnectorImportSheet(existingNames: Set(servers.map(\.name))) { created in
                reloadList()
                selection = created.first?.id ?? selection
            }
        }
        .onAppear(perform: reloadList)
        .onChange(of: service.statuses, reloadList)
    }

    private func status(for id: UUID) -> MCPConnectionStatus? {
        service.statuses.first { $0.id == id }
    }

    private func reloadList() {
        servers = service.store.all()
    }

    /// Saves an edit, and only reconnects when the change actually warrants it: typing in a text
    /// field shouldn't restart the connector on every keystroke.
    private func save(_ server: MCPServerConfig) {
        let previous = servers.first { $0.id == server.id }
        service.store.save(server)
        reloadList()
        if previous?.isEnabled != server.isEnabled {
            service.reload()
        } else if previous?.disabledTools != server.disabledTools
            || previous?.readOnlyTools != server.readOnlyTools {
            service.refreshTools(server.id)
        }
    }

    private func add() {
        let server = MCPServerConfig(name: "New Connector", isEnabled: false)
        service.store.save(server)
        reloadList()
        selection = server.id
    }

    private func reconnectSelected() {
        guard let id = selection, let server = servers.first(where: { $0.id == id }) else { return }
        service.reconnect(server)
    }

    private func deleteSelected() {
        guard let id = selection else { return }
        service.disconnect(id)
        service.store.delete(id: id)
        selection = nil
        reloadList()
    }
}

private struct ConnectorRow: View {
    @State private var service = MCPService.shared
    let server: MCPServerConfig
    let status: MCPConnectionStatus?
    let setEnabled: (Bool) -> Void

    var body: some View {
        HStack {
            Image(systemName: "powerplug")
                .frame(width: 20)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(server.name.isEmpty ? "Untitled" : server.name)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Toggle("Enabled", isOn: Binding(get: { server.isEnabled }, set: { setEnabled($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .tag(server.id)
    }

    private var detail: String {
        guard server.isEnabled else { return "Off" }
        guard server.isUsable else { return "Not configured yet" }
        if service.signingIn.contains(server.id) { return "Signing in…" }
        if status?.needsSignIn == true { return "Needs sign-in" }
        if let error = status?.error { return error }
        if status?.isConnected == true {
            let count = status?.toolCount ?? 0
            return count == 1 ? "Connected · 1 tool" : "Connected · \(count) tools"
        }
        return "Connecting…"
    }
}

// MARK: - Editor

private struct ConnectorEditor: View {
    let server: MCPServerConfig
    let status: MCPConnectionStatus?
    let save: (MCPServerConfig) -> Void

    @State private var service = MCPService.shared
    @State private var secretKey = ""
    @State private var secretValue = ""
    @State private var clientSecret = ""

    var body: some View {
        Section("Connector") {
            TextField("Name", text: binding(\.name))
            Picker("Type", selection: binding(\.kind)) {
                Text("Local program").tag(MCPServerConfig.Kind.stdio)
                Text("Remote server").tag(MCPServerConfig.Kind.http)
            }
            switch server.kind {
            case .stdio:
                TextField("Command", text: binding(\.command), prompt: Text("npx"))
                TextField("Arguments", text: argumentsBinding, prompt: Text("-y some-mcp-server"))
                TextField("Working Directory", text: binding(\.workingDirectory), prompt: Text("Home folder"))
            case .http:
                TextField("Address", text: binding(\.url), prompt: Text("https://example.com/mcp"))
            }
            if server.kind == .http { signInRows }
            if let error = status?.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
        }
        if server.kind == .http { oauthApp }
        Section {
            ForEach(server.secretKeys, id: \.self) { key in
                LabeledContent(key) {
                    HStack {
                        Text("Saved in the Keychain").foregroundStyle(.secondary)
                        Button("Remove") { clearSecret(key) }.controlSize(.small)
                    }
                }
            }
            HStack {
                TextField(secretLabel, text: $secretKey)
                SecureField("Value", text: $secretValue)
                Button("Save", action: addSecret)
                    .disabled(secretKey.trimmingCharacters(in: .whitespaces).isEmpty || secretValue.isEmpty)
            }
        } header: {
            Text(server.kind == .stdio ? "Secret Environment Variables" : "Secret Headers")
        } footer: {
            SettingsFooter("Values are kept in your Keychain, never in Nemo's settings file.")
        }
    }

    // MARK: Sign-in

    private var isSigningIn: Bool { service.signingIn.contains(server.id) }
    private var isSignedIn: Bool { service.isSignedIn(server.id) }

    @ViewBuilder private var signInRows: some View {
        if isSigningIn {
            LabeledContent("Sign-in") {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser…").foregroundStyle(.secondary)
                    Button("Cancel") { service.cancelSignIn(server.id) }.controlSize(.small)
                }
            }
        } else if status?.needsSignIn == true {
            LabeledContent("Sign-in") {
                HStack {
                    Text(status?.signInMessage ?? "Needs sign-in").foregroundStyle(.orange).lineLimit(2)
                    Button("Sign In") { service.signIn(server) }.controlSize(.small)
                }
            }
        } else if isSignedIn {
            LabeledContent("Sign-in") {
                HStack {
                    Text("Signed in").foregroundStyle(.secondary)
                    Button("Sign Out") { service.signOut(server) }.controlSize(.small)
                }
            }
        }
        if let message = service.signInErrors[server.id] {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.callout)
        }
    }

    private var oauthApp: some View {
        Section {
            TextField("Client ID", text: clientIDBinding, prompt: Text("Only if the server needs your own app"))
            SecureField("Client Secret", text: $clientSecret, prompt: Text(service.store.oauth.clientSecret(for: server.id) == nil ? "Optional" : "Saved in the Keychain"))
                .onSubmit(saveClientSecret)
            TextField("Scopes", text: optionalBinding(\.oauthScopes), prompt: Text("Server default"))
            TextField("Redirect Port", text: portBinding, prompt: Text("Any free port"))
            HStack {
                Button("Save Client Secret", action: saveClientSecret)
                    .controlSize(.small)
                    .disabled(clientSecret.isEmpty)
                Button("Sign In") { saveClientSecret(); service.signIn(server) }
                    .controlSize(.small)
                    .disabled(isSigningIn || !server.isUsable)
            }
        } header: {
            Text("Sign-in Settings")
        } footer: {
            SettingsFooter("Most servers register Nemo automatically and need none of this. For servers that don't, such as Slack, register your own app with the vendor, add http://127.0.0.1:<port>/callback as its redirect URL, and enter its client ID and secret here. The secret is kept in your Keychain.")
        }
    }

    private var clientIDBinding: Binding<String> { optionalBinding(\.oauthClientID) }

    private func optionalBinding(_ path: WritableKeyPath<MCPServerConfig, String?>) -> Binding<String> {
        Binding(get: { server[keyPath: path] ?? "" },
                set: { value in
                    var updated = server
                    let trimmed = value.trimmingCharacters(in: .whitespaces)
                    updated[keyPath: path] = trimmed.isEmpty ? nil : value
                    save(updated)
                })
    }

    private var portBinding: Binding<String> {
        Binding(get: { server.oauthRedirectPort.map(String.init) ?? "" },
                set: { value in
                    var updated = server
                    let digits = value.filter(\.isNumber)
                    updated.oauthRedirectPort = Int(digits).flatMap { (1...65535).contains($0) ? $0 : nil }
                    save(updated)
                })
    }

    private func saveClientSecret() {
        guard !clientSecret.isEmpty else { return }
        service.store.oauth.setClientSecret(clientSecret.trimmingCharacters(in: .whitespacesAndNewlines), for: server.id)
        clientSecret = ""
    }

    private var secretLabel: String { server.kind == .stdio ? "Variable" : "Header" }

    private func binding<Value>(_ path: WritableKeyPath<MCPServerConfig, Value>) -> Binding<Value> {
        Binding(get: { server[keyPath: path] },
                set: { value in
                    var updated = server
                    updated[keyPath: path] = value
                    save(updated)
                })
    }

    /// Arguments are edited as one space-separated line, which is how they're usually written down.
    private var argumentsBinding: Binding<String> {
        Binding(get: { server.arguments.joined(separator: " ") },
                set: { value in
                    var updated = server
                    updated.arguments = value.split(separator: " ").map(String.init)
                    save(updated)
                })
    }

    private func addSecret() {
        let key = secretKey.trimmingCharacters(in: .whitespaces)
        MCPService.shared.store.setSecret(secretValue, for: key, server: server)
        secretKey = ""
        secretValue = ""
        MCPService.shared.reload()
    }

    private func clearSecret(_ key: String) {
        MCPService.shared.store.setSecret(nil, for: key, server: server)
        MCPService.shared.reload()
    }
}

// MARK: - Tools

private struct ConnectorTools: View {
    let server: MCPServerConfig
    let tools: [MCPToolDescriptor]
    let save: (MCPServerConfig) -> Void

    var body: some View {
        Section {
            if tools.isEmpty {
                Text("No tools yet. Connect the connector to see what it offers.")
                    .foregroundStyle(.secondary)
            }
            ForEach(tools, id: \.name) { tool in
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(tool.name, isOn: enabled(tool.name))
                    if !tool.description.isEmpty {
                        Text(tool.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Toggle("Treat as read-only", isOn: readOnly(tool.name))
                        .font(.caption)
                        .disabled(server.disabledTools.contains(tool.name))
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Tools")
        } footer: {
            SettingsFooter("A read-only tool runs without asking. Only tick that for tools you know can't change anything — the server's own word isn't enough.")
        }
    }

    private func enabled(_ name: String) -> Binding<Bool> {
        Binding(get: { !server.disabledTools.contains(name) },
                set: { isOn in
                    var updated = server
                    if isOn {
                        updated.disabledTools.removeAll { $0 == name }
                    } else if !updated.disabledTools.contains(name) {
                        updated.disabledTools.append(name)
                    }
                    save(updated)
                })
    }

    private func readOnly(_ name: String) -> Binding<Bool> {
        Binding(get: { server.readOnlyTools.contains(name) },
                set: { isOn in
                    var updated = server
                    if isOn {
                        if !updated.readOnlyTools.contains(name) { updated.readOnlyTools.append(name) }
                    } else {
                        updated.readOnlyTools.removeAll { $0 == name }
                    }
                    save(updated)
                })
    }
}
