import NemoHermes
import SwiftUI

/// Dashboard sessions are not the OpenAI-compatible Hermes Agent Gateway provider.
struct HermesServerSection: View {
    @State private var settings = HermesServerSettings.shared
    @State private var draft = HermesServerSettings.Draft()
    @State private var status: Status = .idle
    @State private var loadedAddress = ""
    @State private var loadedUsername = ""

    private enum Status {
        case idle, working, success(String), failure(String)
    }

    var body: some View {
        Section {
            Text("Live sessions on your Hermes Dashboard")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Dashboard URL", text: $draft.dashboardURL, prompt: Text("https://your-server"))
            if draft.dashboardURL.lowercased().hasPrefix("http://") {
                Text("HTTP does not encrypt your sign-in or conversations. Use a trusted network or HTTPS.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Picker("Sign-in", selection: $draft.authentication) {
                Text("Password").tag(HermesServerSettings.Authentication.password)
                Text("No password (local Dashboard)").tag(HermesServerSettings.Authentication.open)
            }
            if draft.authentication == .password {
                TextField("Username", text: $draft.username)
                SecureField("Password", text: $draft.password)
            } else {
                Text("Anyone who can reach this Dashboard can use its agent. Only use this on a trusted network.")
                    .font(.caption).foregroundStyle(.orange)
            }
            TextField("Default profile", text: $draft.defaultProfile)
            TextField("Expected server ID (optional)", text: $draft.expectedInstallID)
            DisclosureGroup("Connection headers (optional)") {
                ForEach($draft.headers) { $header in
                    HStack {
                        TextField("Header name", text: $header.name)
                        SecureField("Value", text: $header.value)
                        Button(role: .destructive) {
                            draft.headers.removeAll { $0.id == header.id }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Remove header")
                    }
                }
                Button("Add Header") { draft.headers.append(.init()) }
                    .controlSize(.small)
            }
            HStack {
                Button("Save", action: save)
                Button("Test Connection", action: test)
                Spacer()
                statusView
            }
        } header: {
            Text("Hermes Server")
        } footer: {
            SettingsFooter("Use the Dashboard address for live Hermes sessions. This is separate from the Hermes Agent Gateway (/v1) provider used by Quick AI and AI commands. Passwords and connection header values are kept in Keychain. Changing the address clears them; testing saves these settings and sends them to this address.")
        }
        .disabled(isWorking)
        .onAppear {
            do {
                let saved = try settings.draft()
                loadedAddress = saved.dashboardURL; loadedUsername = saved.username
                draft = saved
            }
            catch { status = .failure("Couldn't read the saved sign-in from Keychain.") }
        }
        .onChange(of: draft) { status = .idle }
        .onChange(of: draft.dashboardURL) { _, address in
            guard address != loadedAddress else { return }
            loadedAddress = address
            draft.password = ""
            for index in draft.headers.indices { draft.headers[index].value = "" }
        }
        .onChange(of: draft.username) { _, username in
            guard username != loadedUsername else { return }
            loadedUsername = username
            draft.password = ""
        }
    }

    private var isWorking: Bool { if case .working = status { true } else { false } }

    @ViewBuilder private var statusView: some View {
        switch status {
        case .idle: EmptyView()
        case .working:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
        case .success(let message):
            Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failure(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).lineLimit(2).help(message)
        }
    }

    private func save() {
        do { try settings.save(draft); status = .success("Saved") }
        catch { status = .failure(Self.message(for: error)) }
    }

    private func test() {
        do { try settings.save(draft) }
        catch { status = .failure(Self.message(for: error)); return }
        status = .working
        Task {
            do {
                _ = try await settings.testConnection()
                status = .success("Connected")
            } catch {
                status = .failure(Self.message(for: error))
            }
        }
    }

    private static func message(for error: Error) -> String {
        if let error = error as? HermesError {
            switch error {
            case .invalidAddress: return "Enter a valid Dashboard URL and profile."
            case .invalidHeader: return "Check the connection header names and values."
            case .differentHost, .wrongIdentity: return "Wrong server. Check the address and expected server ID."
            case .outdated: return "This server version is too old. Update Hermes and try again."
            case .signInChanged, .browserSignInRequired, .rejected(401), .rejected(403):
                return "Sign-in needed. Check your username, password and sign-in method."
            case .unsupported, .gatewayListener: return "This address doesn't offer compatible Hermes Dashboard sessions."
            default: break
            }
        }
        if error is HermesCredentialStoreError { return "Couldn't save the sign-in in Keychain." }
        return "Couldn't reach the server. Check the address, network and connection headers."
    }
}
