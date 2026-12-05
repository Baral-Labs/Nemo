import NemoMCP
import SwiftUI

/// "Add from Catalog": the curated connectors, with the setup each one needs.
struct ConnectorCatalogSheet: View {
    let existing: [MCPServerConfig]
    let added: (MCPServerConfig) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var service = MCPService.shared
    @State private var expanded: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(MCPCatalog.all) { entry in
                        CatalogRow(entry: entry, isAdded: isAdded(entry), isExpanded: expanded == entry.id,
                                   toggle: { expanded = expanded == entry.id ? nil : entry.id },
                                   add: { token, clientID, clientSecret in
                                       let server = service.add(entry, token: token, clientID: clientID, clientSecret: clientSecret)
                                       added(server)
                                       dismiss()
                                   })
                    }
                } footer: {
                    SettingsFooter("Setup details come from each vendor's own documentation. Nothing is sent anywhere until you add a connector and sign in or give it a token.")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 520, height: 520)
    }

    private func isAdded(_ entry: MCPCatalogEntry) -> Bool {
        existing.contains { $0.catalogID == entry.id }
    }
}

private struct CatalogRow: View {
    let entry: MCPCatalogEntry
    let isAdded: Bool
    let isExpanded: Bool
    let toggle: () -> Void
    let add: (_ token: String, _ clientID: String, _ clientSecret: String) -> Void

    @State private var token = ""
    @State private var clientID = ""
    @State private var clientSecret = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name)
                    Text(entry.summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isAdded {
                    Label("Added", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Button(isExpanded ? "Hide" : "Set Up", action: toggle).controlSize(.small)
                }
            }
            if isExpanded && !isAdded {
                Text(entry.setup).font(.caption).foregroundStyle(.secondary)
                Text(authSummary).font(.caption).foregroundStyle(.secondary)
                if let prompt = entry.tokenPrompt {
                    SecureField(prompt, text: $token)
                }
                if entry.needsOwnOAuthApp {
                    TextField("Client ID", text: $clientID)
                    SecureField("Client Secret", text: $clientSecret, prompt: Text("Optional"))
                }
                HStack {
                    Link("Documentation", destination: entry.docsURL).font(.caption)
                    Spacer()
                    Button("Add Connector") { add(token, clientID, clientSecret) }
                        .controlSize(.small)
                        .disabled(!canAdd)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var canAdd: Bool {
        if entry.tokenPrompt != nil, entry.secret(forToken: token) == nil { return false }
        if entry.needsOwnOAuthApp, clientID.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        return true
    }

    private var authSummary: String {
        switch entry.auth {
        case .oauth(let needsOwnApp):
            needsOwnApp ? "Signs in through your browser, using your own app." : "Signs in through your browser."
        case .tokenHeader, .tokenEnvironment:
            "Needs a token, which is kept in your Keychain."
        case .none:
            "No credentials to manage in Nemo."
        }
    }
}

/// "Import JSON": pasted `{"mcpServers": {…}}` configs, as used by Claude Desktop and Cursor.
struct ConnectorImportSheet: View {
    let existingNames: Set<String>
    let imported: ([MCPServerConfig]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var service = MCPService.shared
    @State private var text = ""
    @State private var message: String?
    @State private var skipped: [MCPConfigImporter.Skipped] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Import from JSON").font(.headline)
            Text("Paste a standard MCP configuration with an mcpServers object. Local programs (command, args, env) and remote servers (url, headers) both work. Local programs are added switched off: check each command before turning it on. Values that look like secrets go to your Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 200)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            if let message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            ForEach(Array(skipped.enumerated()), id: \.offset) { _, item in
                Text("Skipped \(item.name): \(item.reason)").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Import", action: importConfig)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 520, height: 420)
    }

    private func importConfig() {
        do {
            let result = try MCPConfigImporter.parse(text, existingNames: existingNames)
            skipped = result.skipped
            guard !result.servers.isEmpty else {
                message = result.skipped.isEmpty ? "Nothing to import." : "Nothing was imported."
                return
            }
            let created = service.importServers(result)
            imported(created)
            if result.skipped.isEmpty {
                dismiss()
            } else {
                message = nil
                text = ""
            }
        } catch {
            skipped = []
            message = error.localizedDescription
        }
    }
}
