import AppKit
import SwiftUI
import NemoCore

/// Focus (blocked apps and websites, default length) and what the menu bar shows (next meeting).
struct FocusSettingsView: View {
    @State private var apps = FocusSettings.blockedApps
    @State private var sites = FocusSettings.blockedSites
    @State private var newSite = ""
    @State private var siteError: String?
    @State private var defaultMinutes = FocusSettings.defaultMinutes
    /// Apps that can be blocked, scanned once when the pane opens rather than on every redraw.
    @State private var candidates: [(id: String, name: String)] = []

    @AppStorage(NextMeetingSettings.showKey) private var showMeeting = NextMeetingSettings.show
    @AppStorage(NextMeetingSettings.windowKey) private var windowMinutes = 60
    @AppStorage(NextMeetingSettings.alwaysKey) private var alwaysShow = false
    @AppStorage(NextMeetingSettings.onlyLinksKey) private var onlyLinks = false
    @AppStorage(NextMeetingSettings.titleLimitKey) private var titleLimit = 16

    var body: some View {
        SettingsForm(pane: .focus) {
            Section {
                Stepper(value: $defaultMinutes, in: 1...480, step: 5) {
                    LabeledContent("Default length", value: "\(defaultMinutes) min")
                }
                .onChange(of: defaultMinutes) { _, value in FocusSettings.defaultMinutes = value }
            } header: {
                Text("Focus")
            } footer: {
                SettingsFooter("Type focus in the launcher, or focus 45m. A countdown shows in the menu bar and End Focus is always one click away. Apps already running when a session starts are hidden; apps opened during it are quit politely (unsaved-changes prompts still appear).")
            }

            Section {
                if apps.isEmpty {
                    Text("No blocked apps").foregroundStyle(.secondary)
                }
                ForEach(apps, id: \.self) { id in
                    HStack {
                        Text(Self.name(for: id))
                        Spacer()
                        Text(id).font(.caption).foregroundStyle(.secondary)
                        Button { apps.removeAll { $0 == id }; FocusSettings.blockedApps = apps } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Menu("Add App") {
                    ForEach(candidates.filter { !apps.contains($0.id) }, id: \.id) { app in
                        Button(app.name) { apps.append(app.id); FocusSettings.blockedApps = apps }
                    }
                }
                .menuIndicator(.visible)
            } header: {
                Text("Blocked apps")
            } footer: {
                SettingsFooter("Nemo, Finder and system apps can't be blocked.")
            }

            Section {
                if sites.isEmpty {
                    Text("No blocked websites").foregroundStyle(.secondary)
                }
                ForEach(sites, id: \.self) { site in
                    HStack {
                        Text(site)
                        Spacer()
                        Button { sites.removeAll { $0 == site }; FocusSettings.blockedSites = sites } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("example.com", text: $newSite).onSubmit(addSite)
                    Button("Add", action: addSite).disabled(newSite.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Menu("Add Preset") {
                    ForEach(FocusPresets.websites) { preset in
                        Button(preset.name) { addSites(preset.domains) }
                    }
                }
                .menuIndicator(.visible)
            } header: {
                Text("Blocked websites")
            } footer: {
                if let siteError {
                    Text(siteError).font(.caption).foregroundStyle(.red)
                } else {
                    SettingsFooter("A domain also blocks its subdomains. Every couple of seconds during Focus, Nemo checks the active tab in Safari and Chromium browsers and closes it if it's on a blocked site. This needs Automation permission for the browser, and can't see unsaved form data, so Chromium browsers may ask before leaving a page with edits.")
                }
            }

            Section {
                Toggle("Show next meeting in the menu bar", isOn: $showMeeting)
                    .onChange(of: showMeeting) { _, enabled in
                        if enabled && !NextMeetingSettings.hasCalendarAccess {
                            Task {
                                _ = await AgendaStore.shared.ensureAccess(to: .event)
                                NextMeetingService.shared.refresh()
                            }
                        } else {
                            NextMeetingService.shared.refresh()
                        }
                    }
                Picker("Show it when it starts within", selection: $windowMinutes) {
                    ForEach([15, 30, 60, 120, 240], id: \.self) { Text($0 < 60 ? "\($0) minutes" : "\($0 / 60) hour\($0 == 60 ? "" : "s")").tag($0) }
                }
                .disabled(!showMeeting || alwaysShow)
                Toggle("Always show the next meeting today", isOn: $alwaysShow).disabled(!showMeeting)
                Toggle("Only meetings with a video call link", isOn: $onlyLinks).disabled(!showMeeting)
                Stepper(value: $titleLimit, in: 6...20) {
                    LabeledContent("Title length", value: "\(titleLimit) characters")
                }
                .disabled(!showMeeting)
            } header: {
                Text("Next meeting")
            } footer: {
                SettingsFooter("Skips all-day, declined and cancelled events. The menu shows a Join button for Zoom, Google Meet, Teams, Webex and Slack huddle links. A running timer or Focus session takes the menu bar text first.")
            }
            .onChange(of: windowMinutes) { _, _ in NextMeetingService.shared.refresh() }
            .onChange(of: alwaysShow) { _, _ in NextMeetingService.shared.refresh() }
            .onChange(of: onlyLinks) { _, _ in NextMeetingService.shared.refresh() }
            .onChange(of: titleLimit) { _, _ in NextMeetingService.shared.refresh() }
        }
        .task { candidates = Self.candidateApps() }
    }

    private func addSite() {
        let text = newSite.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        guard let domain = DomainMatcher.normalize(text) else {
            siteError = "“\(text)” isn't a valid domain."
            return
        }
        siteError = nil
        addSites([domain])
        newSite = ""
    }

    private func addSites(_ domains: [String]) {
        for domain in domains where !sites.contains(domain) { sites.append(domain) }
        FocusSettings.blockedSites = sites
    }

    private static func name(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Running regular apps first, then installed ones in /Applications, minus protected ones.
    private static func candidateApps() -> [(id: String, name: String)] {
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var result: [(id: String, name: String)] = []
        func add(_ id: String?, _ name: String?) {
            guard let id, let name, !seen.contains(id), BlockedAppPolicy.canBlock(id, ownBundleIdentifier: own) else { return }
            seen.insert(id)
            result.append((id, name))
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            add(app.bundleIdentifier, app.localizedName)
        }
        let running = result
        var installed: [(id: String, name: String)] = []
        for directory in ["/Applications", "/System/Applications"] {
            let urls = (try? FileManager.default.contentsOfDirectory(at: URL(filePath: directory), includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension == "app" {
                let before = result.count
                add(Bundle(url: url)?.bundleIdentifier, url.deletingPathExtension().lastPathComponent)
                if result.count > before { installed.append(result.removeLast()) }
            }
        }
        return running.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            + installed.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
