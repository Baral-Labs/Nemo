import AppKit
import NemoCore
import SwiftUI
import UniformTypeIdentifiers

struct LinkRoutingSettingsView: View {
    @State private var configuration = Preferences.safariLinkRouting
    @State private var isDefaultBrowser = LinkRouter.shared.isDefaultBrowser
    @State private var lastError = LinkRouter.shared.lastError
    @State private var safariProfiles: [String] = []
    @State private var chromiumProfiles: [String: [ProfileOption]] = [:]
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
                            LinkRouter.shared.openDefaultBrowserSettings()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                isDefaultBrowser = LinkRouter.shared.isDefaultBrowser
                            }
                        }
                    }
                }
                Toggle("Use link routing", isOn: $configuration.enabled)
                LinkTargetPickers(
                    target: $configuration.defaultTarget,
                    browsers: browserChoices(for: configuration.defaultTarget.browserBundleID),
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
                SettingsFooter("In System Settings, choose Nemo as the default web browser so links from Mail, Slack, Notes and other apps pass through this router. macOS confirms the two web schemes separately when apps request them directly, so Nemo lets you choose once in one screen. Links open in the default browser unless a rule matches. With routing off, every link opens in Safari without profile changes.")
            }

            Section {
                if configuration.rules.isEmpty {
                    Text("No rules yet. The default browser handles every link.")
                        .foregroundStyle(.secondary)
                }
                ForEach($configuration.rules) { $rule in
                    RuleRow(
                        rule: $rule,
                        browsers: browserChoices(for: rule.target.browserBundleID),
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
                SettingsFooter("The first matching rule wins. A domain also matches its subdomains. Use *.example.com to match subdomains without matching the root domain. “From app” limits a rule to links sent by the apps you choose. Profile names must match the browser's own profile names.")
            }

            Section {
                HStack {
                    TextField("https://example.com/page", text: $testURL)
                        .textFieldStyle(.roundedBorder)
                    if let outcome = testOutcome {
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
                        if !outcome.failed, let url = testURLValue {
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
                SettingsFooter("Safari has no public profile-opening command. \(PasteSimulator.profileControlPermissionName) lets Nemo select New [Profile] Window; Safari Automation lets it open the link in the resulting window. Chromium browsers take profiles on the command line and need neither. “Request Safari Access” sends a read-only Apple Event so Safari appears under Nemo in Automation settings.")
            }
        }
        .onChange(of: configuration) {
            Preferences.safariLinkRouting = configuration
        }
        .onAppear {
            isDefaultBrowser = LinkRouter.shared.isDefaultBrowser
            lastError = LinkRouter.shared.lastError
            loadChromiumProfiles()
            Task { await detectSafariProfiles(launchIfNeeded: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isDefaultBrowser = LinkRouter.shared.isDefaultBrowser
        }
        .onReceive(NotificationCenter.default.publisher(for: .linkRoutingStatusChanged)) { _ in
            lastError = LinkRouter.shared.lastError
        }
    }

    /// Installed browsers from the supported list. A saved browser that is no longer installed stays selectable, marked as missing.
    private func browserChoices(for savedBundleID: String) -> [LinkRoutingBrowser] {
        var choices = LinkRoutingBrowsers.supported.filter { LinkAppInfo.isInstalled(bundleID: $0.bundleID) }
        if !choices.contains(where: { $0.bundleID.caseInsensitiveCompare(savedBundleID) == .orderedSame }),
           let saved = LinkRoutingBrowsers.supported.first(where: { $0.bundleID.caseInsensitiveCompare(savedBundleID) == .orderedSame }) {
            choices.append(LinkRoutingBrowser(bundleID: saved.bundleID, name: "\(saved.name) (not installed)", kind: saved.kind))
        }
        return choices
    }

    private func profileOptions(for bundleID: String) -> [ProfileOption] {
        switch LinkRoutingBrowsers.kind(forBundleID: bundleID) {
        case .safari:
            return safariProfiles.map { ProfileOption(directory: $0, label: $0) }
        case .chromium:
            return chromiumProfiles[bundleID.lowercased()] ?? [ProfileOption(directory: "Default", label: "Default")]
        case .other:
            return []
        }
    }

    private func loadChromiumProfiles() {
        for browser in LinkRoutingBrowsers.supported where browser.kind == .chromium {
            guard let definition = LinkRoutingBrowsers.chromiumDefinition(forBundleID: browser.bundleID) else { continue }
            let options = ChromiumLocalState.profiles(for: definition).map { profile in
                ProfileOption(
                    directory: profile.directory,
                    label: profile.displayName == profile.directory ? profile.directory : "\(profile.displayName) (\(profile.directory))"
                )
            }
            chromiumProfiles[browser.bundleID.lowercased()] = options.isEmpty
                ? [ProfileOption(directory: "Default", label: "Default")]
                : options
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

    private var testOutcome: (text: String, note: String?, failed: Bool)? {
        guard let url = testURLValue else { return nil }
        do {
            let route = try LinkRouter.shared.preview(url, configuration: configuration)
            return (routeLabel(route), route.fallbackNotice, false)
        } catch {
            return (error.localizedDescription, nil, true)
        }
    }

    private func routeLabel(_ route: LinkRoute) -> String {
        switch route.plan {
        case .safari(let profile?):
            return "\(route.browserName) · \(profile)"
        case .chromium(let bundleID, let directory):
            let profile = profileOptions(for: bundleID).first { $0.directory == directory }?.label ?? directory
            return "\(route.browserName) · \(profile)"
        case .safari, .app:
            return route.browserName
        }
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
            // Safari profile names only apply to Safari targets, so other browsers keep their own profiles.
            let savedSafariDefault = configuration.defaultTarget.browserBundleID.caseInsensitiveCompare(LinkRoutingBrowsers.safariBundleID) == .orderedSame
                ? configuration.defaultTarget.profile
                : nil
            if let defaultProfile = canonicalProfile(for: savedSafariDefault ?? "", in: profiles) ?? profiles.first {
                if savedSafariDefault != nil {
                    configuration.defaultTarget = .safari(profile: defaultProfile)
                }
                for index in configuration.rules.indices where configuration.rules[index].target.browserBundleID.caseInsensitiveCompare(LinkRoutingBrowsers.safariBundleID) == .orderedSame {
                    let ruleProfile = configuration.rules[index].target.profile ?? ""
                    configuration.rules[index].target = .safari(
                        profile: canonicalProfile(for: ruleProfile, in: profiles) ?? defaultProfile
                    )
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

/// A profile choice: `directory` is what the target stores, `label` is what the user sees.
private struct ProfileOption: Identifiable, Hashable {
    let directory: String
    let label: String

    var id: String { directory }
}

/// Icons and names for apps, read from Launch Services.
@MainActor
private enum LinkAppInfo {
    static func url(bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    static func isInstalled(bundleID: String) -> Bool {
        url(bundleID: bundleID) != nil
    }

    static func name(bundleID: String) -> String {
        guard let url = url(bundleID: bundleID) else {
            return LinkRoutingBrowsers.name(forBundleID: bundleID) ?? bundleID
        }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func icon(bundleID: String) -> NSImage {
        guard let url = url(bundleID: bundleID) else {
            return NSWorkspace.shared.icon(for: .application)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// The Browser and Profile menus for one target. Profiles appear only for Safari and Chromium browsers.
private struct LinkTargetPickers: View {
    @Binding var target: LinkRoutingTarget
    let browsers: [LinkRoutingBrowser]
    let profileOptions: (String) -> [ProfileOption]

    var body: some View {
        let options = profileOptions(target.browserBundleID)
        let kind = LinkRoutingBrowsers.kind(forBundleID: target.browserBundleID)
        HStack(spacing: 8) {
            Picker("Browser", selection: browserBinding) {
                ForEach(browsers) { browser in
                    Label {
                        Text(browser.name)
                    } icon: {
                        Image(nsImage: LinkAppInfo.icon(bundleID: browser.bundleID))
                    }
                    .tag(browser.bundleID)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 200)
            if kind == .safari || kind == .chromium {
                if options.isEmpty {
                    Text("Detect Safari profiles above")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Profile", selection: profileBinding) {
                        ForEach(options) { option in
                            Text(option.label).tag(option.directory)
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
            get: { target.browserBundleID },
            set: { bundleID in
                target = LinkRoutingTarget(browserBundleID: bundleID, profile: profileOptions(bundleID).first?.directory)
            }
        )
    }

    private var profileBinding: Binding<String> {
        Binding(
            get: { target.profile ?? profileOptions(target.browserBundleID).first?.directory ?? "" },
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
                HStack(spacing: 4) {
                    Image(nsImage: LinkAppInfo.icon(bundleID: bundleID))
                        .resizable()
                        .frame(width: 14, height: 14)
                    Text(LinkAppInfo.name(bundleID: bundleID))
                        .font(.callout)
                    Button {
                        bundleIDs.removeAll { $0 == bundleID }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(LinkAppInfo.name(bundleID: bundleID))")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
            }
            Menu {
                ForEach(runningAppChoices, id: \.bundleID) { app in
                    Button {
                        bundleIDs.append(app.bundleID)
                    } label: {
                        Label {
                            Text(app.name)
                        } icon: {
                            Image(nsImage: app.icon)
                        }
                    }
                }
                if !runningAppChoices.isEmpty {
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

    private struct AppChoice {
        let bundleID: String
        let name: String
        let icon: NSImage
    }

    private var runningAppChoices: [AppChoice] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> AppChoice? in
                guard let bundleID = app.bundleIdentifier,
                      bundleID != AppIdentity.bundleIdentifier,
                      !bundleIDs.contains(bundleID) else {
                    return nil
                }
                return AppChoice(bundleID: bundleID, name: app.localizedName ?? bundleID, icon: LinkAppInfo.icon(bundleID: bundleID))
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
              bundleID != AppIdentity.bundleIdentifier,
              !bundleIDs.contains(bundleID) else {
            return
        }
        bundleIDs.append(bundleID)
    }
}

private struct RuleRow: View {
    @Binding var rule: LinkRoutingRule
    let browsers: [LinkRoutingBrowser]
    let profileOptions: (String) -> [ProfileOption]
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
