import AppKit
import NemoCore
import SwiftUI
import UniformTypeIdentifiers

struct LinkRoutingSettingsView: View {
    @State private var configuration = Preferences.linkRouting.configuration ?? LinkRoutingConfiguration()
    @State private var settingsError: String?
    @State private var isDefaultBrowser = false
    @State private var browsers: [LinkAppInfo] = []
    @State private var safariProfiles: [LinkProfileOption] = []
    @State private var chromiumProfiles: [String: [LinkProfileOption]] = [:]
    @State private var refreshID = 0
    @State private var isDetectingProfiles = false
    @State private var profileDiscoveryMessage: String?
    @State private var testURL = ""

    var body: some View {
        SettingsForm(pane: .routing) {
            if let lastError = settingsError ?? LinkRouter.shared.lastError {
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
                            LinkRouter.shared.openDefaultBrowserSettings()
                        }
                    }
                }
                Toggle("Use link routing", isOn: $configuration.enabled)
                LinkTargetPickers(
                    target: $configuration.defaultTarget,
                    browsers: browsers,
                    profileOptions: profileOptions(for:)
                )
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
                SettingsFooter("Choose Nemo as your default web browser in System Settings. Links open in the browser you select here unless a rule matches. With routing off, links open in Safari without switching profiles.")
            }

            Section {
                if configuration.rules.isEmpty {
                    Text("No rules yet. The default browser handles every link.")
                        .foregroundStyle(.secondary)
                }
                ForEach($configuration.rules) { $rule in
                    RuleRow(
                        rule: $rule,
                        browsers: browsers,
                        profileOptions: profileOptions(for:),
                        moveUp: { move(ruleID: rule.id, offset: -1) },
                        moveDown: { move(ruleID: rule.id, offset: 1) },
                        delete: { configuration.rules.removeAll { $0.id == rule.id } }
                    )
                }
                Button("Add Rule", systemImage: "plus") {
                    configuration.rules.append(LinkRoutingRule(website: "example.com", target: configuration.defaultTarget))
                }
            } header: {
                Text("Website Rules")
            } footer: {
                SettingsFooter("The first matching rule wins. example.com includes subdomains. Use *.example.com for subdomains only. Choose apps under “From” to limit a rule to links from those apps.")
            }

            Section {
                HStack {
                    TextField("https://example.com/page", text: $testURL)
                        .textFieldStyle(.roundedBorder)
                    if let url = testURLValue {
                        let outcome = testOutcome(for: url)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(outcome.text)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(outcome.failed ? Color.orange.opacity(0.15) : Color.blue.opacity(0.12), in: Capsule())
                            if let note = outcome.note {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !outcome.failed {
                            Button("Open") {
                                LinkRouter.shared.handle(url, sourceAppBundleID: nil)
                            }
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
                SettingsFooter("Shows the browser and profile that would open the link. Click Open to try it.")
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
                SettingsFooter("Nemo needs these permissions only to switch Safari profiles and open links in them. Click “Request Safari Access” to show Safari in Automation settings.")
            }
        }
        .disabled(settingsError != nil)
        .onChange(of: configuration) { previous, updated in
            if !Preferences.linkRouting.save(updated, replacing: previous) {
                settingsError = "Your saved rules changed. Reopen Routing to see them."
            }
        }
        .onAppear {
            if Preferences.linkRouting.configuration == nil {
                settingsError = "Nemo couldn't read your saved rules. They haven't been changed."
            }
        }
        .task { await detectSafariProfiles(launchIfNeeded: false) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshID += 1
        }
        .task(id: refreshID) {
            isDefaultBrowser = LinkRouter.shared.isDefaultBrowser
            browsers = LinkRoutingBrowser.supported.compactMap { browser in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else { return nil }
                return LinkAppInfo(bundleID: browser.bundleID, name: browser.name, icon: NSWorkspace.shared.icon(forFile: url.path))
            }
            let profiles = await LinkProfileCache.shared.profiles()
            if !Task.isCancelled { chromiumProfiles = profiles }
        }
    }

    private func profileOptions(for bundleID: String) -> [LinkProfileOption] {
        guard let browser = LinkRoutingBrowser.lookup(bundleID) else { return [] }
        switch browser.kind {
        case .safari:
            return safariProfiles
        case .chromium:
            return chromiumProfiles[browser.bundleID] ?? [.init(id: "Default")]
        case .other:
            return []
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

    private func testOutcome(for url: URL) -> (text: String, note: String?, failed: Bool) {
        do {
            let route = try LinkRouter.shared.preview(url, configuration: configuration)
            return (routeLabel(route), route.fallbackNotice, false)
        } catch {
            return (error.localizedDescription, nil, true)
        }
    }

    private func routeLabel(_ route: LinkRoute) -> String {
        let target = route.target
        guard let profile = target.launchProfile else { return route.browserName }
        let label = profileOptions(for: target.browserBundleID).first { $0.id == profile }?.label ?? profile
        return "\(route.browserName) · \(label)"
    }

    private func move(ruleID: UUID, offset: Int) {
        guard let current = configuration.rules.firstIndex(where: { $0.id == ruleID }) else { return }
        let destination = current + offset
        guard configuration.rules.indices.contains(destination) else { return }
        configuration.rules.swapAt(current, destination)
    }

    private func detectSafariProfiles(launchIfNeeded: Bool) async {
        guard !isDetectingProfiles else { return }
        isDetectingProfiles = true
        defer { isDetectingProfiles = false }
        profileDiscoveryMessage = nil
        do {
            guard let profiles = try await SafariLinkRoutingService.shared.detectSafariProfiles(launchIfNeeded: launchIfNeeded) else {
                profileDiscoveryMessage = "Open Safari or click Detect Profiles to load Safari's profiles."
                return
            }
            // Discovery can be incomplete while Safari starts. Never rewrite saved targets from it.
            safariProfiles = profiles.map { .init(id: $0) }
            profileDiscoveryMessage = profiles.isEmpty
                ? "No named Safari profiles were detected."
                : "Detected \(profiles.count) Safari \(profiles.count == 1 ? "profile" : "profiles")."
        } catch is CancellationError {
            return
        } catch {
            profileDiscoveryMessage = error.localizedDescription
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

private extension LinkProfileOption {
    var label: String { displayName == id ? id : "\(displayName) (\(id))" }
}

private struct LinkAppInfo {
    let bundleID: String
    let name: String
    let icon: NSImage

    @MainActor static func source(_ bundleID: String) -> Self {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
            let name = LinkRoutingBrowser.lookup(bundleID)?.name ?? bundleID
            return Self(bundleID: bundleID, name: name, icon: workspace.icon(for: .application))
        }
        let name = FileManager.default.displayName(atPath: url.path)
        return Self(bundleID: bundleID, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
                    icon: workspace.icon(forFile: url.path))
    }

    @MainActor var label: some View {
        Label { Text(name) } icon: { Image(nsImage: icon) }
    }
}

/// The Browser and Profile menus for one target. Profiles appear only for Safari and Chromium browsers.
private struct LinkTargetPickers: View {
    @Binding var target: LinkRoutingTarget
    let browsers: [LinkAppInfo]
    let profileOptions: (String) -> [LinkProfileOption]

    var body: some View {
        let options = profileOptions(target.browserBundleID)
        let browserID = target.browser?.bundleID ?? target.browserBundleID
        HStack(spacing: 8) {
            Picker("Browser", selection: browserBinding) {
                ForEach(browsers, id: \.bundleID) { browser in
                    browser.label.tag(browser.bundleID)
                }
                if !browsers.contains(where: { $0.bundleID == browserID }) {
                    Text("\(target.browser?.name ?? browserID) (not installed)").tag(browserID)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 200)
            if target.kind != .other {
                if options.isEmpty && target.profile == nil {
                    Text("Detect Safari profiles to choose one")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Profile", selection: profileBinding) {
                        if target.profile == nil {
                            Text("Use default").tag("")
                        }
                        ForEach(options) { option in
                            Text(option.label).tag(option.id)
                        }
                        if let saved = target.profile, !options.contains(where: { $0.id == saved }) {
                            Text(saved).tag(saved)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
            }
        }
    }

    private var browserBinding: Binding<String> {
        Binding(
            get: { target.browser?.bundleID ?? target.browserBundleID },
            set: { bundleID in
                guard bundleID.caseInsensitiveCompare(target.browserBundleID) != .orderedSame else { return }
                target = LinkRoutingTarget(browserBundleID: bundleID, profile: profileOptions(bundleID).first?.id)
            }
        )
    }

    private var profileBinding: Binding<String> {
        Binding(
            get: { target.profile ?? "" },
            set: { profile in
                target = LinkRoutingTarget(browserBundleID: target.browserBundleID, profile: profile)
            }
        )
    }
}

/// Chips for the apps a rule is limited to. An empty list means links from any app.
private struct SourceAppsField: View {
    @Binding var bundleIDs: [String]

    var body: some View {
        HStack(spacing: 6) {
            Text("From")
                .foregroundStyle(.secondary)
            if bundleIDs.isEmpty {
                Text("Any app")
                    .foregroundStyle(.secondary)
            }
            ForEach(bundleIDs, id: \.self) { bundleID in
                let app = LinkAppInfo.source(bundleID)
                HStack(spacing: 4) {
                    Image(nsImage: app.icon)
                        .resizable()
                        .frame(width: 14, height: 14)
                    Text(app.name)
                        .font(.callout)
                    Button {
                        bundleIDs.removeAll { $0 == bundleID }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(app.name)")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
            }
            Menu {
                let choices = runningAppChoices
                ForEach(choices, id: \.bundleID) { app in
                    Button {
                        bundleIDs.append(app.bundleID)
                    } label: {
                        app.label
                    }
                }
                if !choices.isEmpty {
                    Divider()
                }
                Button("Choose App…") {
                    chooseApp()
                }
            } label: {
                Label("Add App", systemImage: "plus")
                    .font(.callout)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .lineLimit(1)
    }

    private var runningAppChoices: [LinkAppInfo] {
        var seen = Set((bundleIDs + [AppIdentity.bundleIdentifier]).map { $0.lowercased() })
        return NSWorkspace.shared.runningApplications
            .compactMap { app -> LinkAppInfo? in
                guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                      seen.insert(id.lowercased()).inserted else { return nil }
                return LinkAppInfo(bundleID: id, name: app.localizedName ?? id, icon: app.icon ?? NSWorkspace.shared.icon(for: .application))
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Choose"
        guard panel.runModal() == .OK,
              let bundleID = panel.url.flatMap({ Bundle(url: $0)?.bundleIdentifier }),
              bundleID.caseInsensitiveCompare(AppIdentity.bundleIdentifier) != .orderedSame,
              !bundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) else {
            return
        }
        bundleIDs.append(bundleID)
    }
}

private struct RuleRow: View {
    @Binding var rule: LinkRoutingRule
    let browsers: [LinkAppInfo]
    let profileOptions: (String) -> [LinkProfileOption]
    let moveUp: () -> Void
    let moveDown: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $rule.enabled)
                .labelsHidden()
                .accessibilityLabel("Enable \(rule.website) rule")
            VStack(alignment: .leading, spacing: 6) {
                TextField("Website", text: $rule.website, prompt: Text("example.com"))
                    .textFieldStyle(.roundedBorder)
                LinkTargetPickers(target: $rule.target, browsers: browsers, profileOptions: profileOptions)
                SourceAppsField(bundleIDs: $rule.sourceAppBundleIDs)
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
