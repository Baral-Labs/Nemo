import AppKit
import NemoCore
import SwiftUI

struct LinkRoutingSettingsView: View {
    @State private var configuration = Preferences.safariLinkRouting
    @State private var isDefaultBrowser = SafariLinkRoutingService.shared.isDefaultBrowser
    @State private var lastError = SafariLinkRoutingService.shared.lastError
    @State private var safariProfiles: [String] = []
    @State private var isDetectingProfiles = false
    @State private var profileDiscoveryMessage: String?
    @State private var testURL = ""

    var body: some View {
        SettingsForm(pane: .routing) {
            if let lastError {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(lastError)
                            .font(.callout)
                    }
                } header: {
                    Text("Last Routing Error")
                }
            }

            Section {
                LabeledContent("Default web browser") {
                    if isDefaultBrowser {
                        Label("Nemo", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button("Open Default Browser Settings…") {
                            SafariLinkRoutingService.shared.openDefaultBrowserSettings()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                isDefaultBrowser = SafariLinkRoutingService.shared.isDefaultBrowser
                            }
                        }
                    }
                }
                Toggle("Route links to Safari profiles", isOn: $configuration.enabled)
                LabeledContent("Default profile") {
                    ProfileField(
                        selection: $configuration.defaultProfile,
                        profiles: safariProfiles
                    )
                }
                if isDetectingProfiles {
                    LabeledContent("Safari profiles") {
                        ProgressView("Detecting…")
                            .controlSize(.small)
                    }
                } else {
                    LabeledContent("Safari profiles") {
                        Button(safariProfiles.isEmpty ? "Detect Profiles" : "Refresh Profiles") {
                            Task { await detectSafariProfiles(launchIfNeeded: true) }
                        }
                    }
                }
                if let profileDiscoveryMessage {
                    Text(profileDiscoveryMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Nemo Browser")
            } footer: {
                SettingsFooter("In System Settings, choose Nemo as the default web browser so links from Mail, Slack, Notes and other apps pass through this router. macOS confirms the two web schemes separately when apps request them directly, so Nemo lets you choose once in one screen. With routing off, Nemo forwards links to Safari without changing profiles.")
            }

            Section {
                if configuration.rules.isEmpty {
                    Text("No rules yet. The default profile handles every link.")
                        .foregroundStyle(.secondary)
                }
                ForEach($configuration.rules) { $rule in
                    RuleRow(
                        rule: $rule,
                        profiles: safariProfiles,
                        moveUp: { move(ruleID: rule.id, offset: -1) },
                        moveDown: { move(ruleID: rule.id, offset: 1) },
                        delete: { configuration.rules.removeAll { $0.id == rule.id } }
                    )
                }
                Button("Add Rule", systemImage: "plus") {
                    configuration.rules.append(
                        SafariLinkRoutingRule(
                            website: "example.com",
                            profile: safariProfiles.contains(configuration.defaultProfile)
                                ? configuration.defaultProfile
                                : safariProfiles.first ?? configuration.defaultProfile
                        )
                    )
                }
            } header: {
                Text("Website Rules")
            } footer: {
                SettingsFooter("The first matching rule wins. A domain also matches its subdomains. Use *.example.com to match subdomains without matching the root domain. Profile names must exactly match Safari.")
            }

            Section {
                HStack {
                    TextField("https://example.com/page", text: $testURL)
                        .textFieldStyle(.roundedBorder)
                    if let url = testURLValue {
                        Text(configuration.profile(for: url))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(.blue.opacity(0.12), in: Capsule())
                        Button("Open") {
                            SafariLinkRoutingService.shared.handle(url)
                        }
                    } else {
                        Text("Enter a URL")
                            .foregroundStyle(.secondary)
                    }
                }
                .labelsHidden()
            } header: {
                Text("Test a Link")
            } footer: {
                SettingsFooter("Shows the profile that would handle the link. Click Open to test routing it in Safari.")
            }

            Section {
                LinkRoutingAppControlRow()
                LabeledContent("Safari Automation") {
                    Button("Request Safari Access…") {
                        Task {
                            await SafariLinkRoutingService.shared.requestSafariAutomationAccess()
                        }
                    }
                }
            } header: {
                Text("Permissions")
            } footer: {
                SettingsFooter("Safari has no public profile-opening command. \(PasteSimulator.profileControlPermissionName) lets Nemo select New [Profile] Window; Safari Automation lets it open the link in the resulting window. “Request Safari Access” sends a read-only Apple Event so Safari appears under Nemo in Automation settings.")
            }
        }
        .onChange(of: configuration) {
            Preferences.safariLinkRouting = configuration
        }
        .onAppear {
            isDefaultBrowser = SafariLinkRoutingService.shared.isDefaultBrowser
            lastError = SafariLinkRoutingService.shared.lastError
            Task { await detectSafariProfiles(launchIfNeeded: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isDefaultBrowser = SafariLinkRoutingService.shared.isDefaultBrowser
        }
        .onReceive(NotificationCenter.default.publisher(for: .safariLinkRoutingStatusChanged)) { _ in
            lastError = SafariLinkRoutingService.shared.lastError
        }
    }

    private var testURLValue: URL? {
        var value = testURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "https://" + value }
        guard let url = URL(string: value),
              ["http", "https"].contains(url.scheme?.lowercased()),
              url.host != nil else {
            return nil
        }
        return url
    }

    private func move(ruleID: UUID, offset: Int) {
        guard let current = configuration.rules.firstIndex(where: { $0.id == ruleID }) else { return }
        let destination = current + offset
        guard configuration.rules.indices.contains(destination) else { return }
        configuration.rules.move(fromOffsets: IndexSet(integer: current), toOffset: destination > current ? destination + 1 : destination)
    }

    private func detectSafariProfiles(launchIfNeeded: Bool) async {
        guard !isDetectingProfiles else { return }
        isDetectingProfiles = true
        profileDiscoveryMessage = nil
        do {
            guard let profiles = try await SafariLinkRoutingService.shared.detectSafariProfiles(launchIfNeeded: launchIfNeeded) else {
                profileDiscoveryMessage = "Open Safari or click Detect Profiles to load Safari's profiles."
                isDetectingProfiles = false
                return
            }
            safariProfiles = profiles
            if let defaultProfile = canonicalProfile(for: configuration.defaultProfile, in: profiles)
                ?? profiles.first {
                configuration.defaultProfile = defaultProfile
                for index in configuration.rules.indices {
                    configuration.rules[index].profile =
                        canonicalProfile(for: configuration.rules[index].profile, in: profiles)
                        ?? defaultProfile
                }
            }
            profileDiscoveryMessage = profiles.isEmpty
                ? "No named Safari profiles were detected."
                : "Detected \(profiles.count) Safari \(profiles.count == 1 ? "profile" : "profiles")."
        } catch {
            profileDiscoveryMessage = error.localizedDescription
        }
        isDetectingProfiles = false
    }

    private func canonicalProfile(for value: String, in profiles: [String]) -> String? {
        profiles.first {
            $0.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }
}

private struct LinkRoutingAppControlRow: View {
    @State private var granted = PasteSimulator.canControlProfileWindows

    var body: some View {
        HStack(spacing: 10) {
            SettingsIcon(symbolName: PasteSimulator.usesSplitAppControlPermission ? "switch.2" : "accessibility",
                         tint: .blue, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(PasteSimulator.profileControlPermissionName)
                Text("Allow Nemo to control Safari so it can select the requested profile window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
            } else {
                Button("Open Settings…") {
                    NSWorkspace.shared.open(AppPermission.accessibility.settingsURL)
                }
            }
        }
        .onAppear {
            granted = PasteSimulator.canControlProfileWindows
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            granted = PasteSimulator.canControlProfileWindows
        }
    }
}

private struct RuleRow: View {
    @Binding var rule: SafariLinkRoutingRule
    let profiles: [String]
    let moveUp: () -> Void
    let moveDown: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $rule.enabled)
                .labelsHidden()
                .accessibilityLabel("Enable \(rule.website) rule")
            VStack(spacing: 5) {
                TextField("Website", text: $rule.website, prompt: Text("example.com"))
                    .textFieldStyle(.roundedBorder)
                ProfileField(selection: $rule.profile, profiles: profiles)
            }
            HStack(spacing: 4) {
                Button("", systemImage: "chevron.up", action: moveUp)
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Move rule up")
                Button("", systemImage: "chevron.down", action: moveDown)
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Move rule down")
                Button("", systemImage: "trash", role: .destructive, action: delete)
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete rule")
            }
        }
        .padding(.vertical, 2)
    }
}

private struct ProfileField: View {
    @Binding var selection: String
    let profiles: [String]

    var body: some View {
        if profiles.isEmpty {
            Text("Detect Safari profiles above")
                .foregroundStyle(.secondary)
                .frame(maxWidth: 220, alignment: .leading)
        } else {
            Picker("", selection: $selection) {
                ForEach(profiles, id: \.self) { profile in
                    Text(profile).tag(profile)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 220)
        }
    }
}
