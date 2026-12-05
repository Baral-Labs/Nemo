import AppKit
import Contacts
import EventKit
import SwiftUI

/// A macOS privacy permission Nemo can use, with how to check and request it.
enum AppPermission: String, CaseIterable, Identifiable {
    case accessibility, fullDiskAccess, contacts, calendars, reminders, screenRecording, automation

    var id: String { rawValue }

    static var visibleCases: [AppPermission] { allCases }

    var title: String {
        switch self {
        case .accessibility: PasteSimulator.profileControlPermissionName
        case .fullDiskAccess: "Full Disk Access"
        case .contacts: "Contacts"
        case .calendars: "Calendars"
        case .reminders: "Reminders"
        case .screenRecording: "Screen Recording"
        case .automation: "Automation"
        }
    }

    var purpose: String {
        switch self {
        case .accessibility: "Control Safari for profile routing, paste into apps, search menu bars and read selected text."
        case .fullDiskAccess: "Read Safari bookmarks and history, and other browsers' data."
        case .contacts: "Search people in the Contacts scope."
        case .calendars: "Show upcoming events in the Calendar scope."
        case .reminders: "Search and complete reminders."
        case .screenRecording: "Capture screenshots and pick colors from the screen."
        case .automation: "Ask Finder and browsers for the current folder, selection or tab."
        }
    }

    var symbolName: String {
        switch self {
        case .accessibility: PasteSimulator.usesSplitAppControlPermission ? "switch.2" : "accessibility"
        case .fullDiskAccess: "externaldrive.fill"
        case .contacts: "person.crop.circle.fill"
        case .calendars: "calendar"
        case .reminders: "checklist"
        case .screenRecording: "rectangle.dashed.badge.record"
        case .automation: "gearshape.2.fill"
        }
    }

    var tint: Color {
        switch self {
        case .accessibility: .blue
        case .fullDiskAccess: .gray
        case .contacts: .brown
        case .calendars: .red
        case .reminders: .orange
        case .screenRecording: .purple
        case .automation: .indigo
        }
    }

    /// On macOS 26.3/27.3+, `Privacy_Accessibility` is the "System & App Protection Override" pane
    /// (`TCCServiceAccessibility`). `Privacy_AccessibilityApps` is reserved for screen readers only.
    private var settingsAnchor: String {
        switch self {
        case .accessibility: "Privacy_Accessibility"
        case .fullDiskAccess: "Privacy_AllFiles"
        case .contacts: "Privacy_Contacts"
        case .calendars: "Privacy_Calendars"
        case .reminders: "Privacy_Reminders"
        case .screenRecording: "Privacy_ScreenCapture"
        case .automation: "Privacy_Automation"
        }
    }

    var settingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(settingsAnchor)")!
    }

    enum Status { case granted, denied, notDetermined, unknown }

    var status: Status {
        switch self {
        case .accessibility:
            return PasteSimulator.canControlApps ? .granted : .denied
        case .fullDiskAccess:
            // TCC.db is only readable with Full Disk Access.
            let path = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
            return FileManager.default.isReadableFile(atPath: path) ? .granted : .denied
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized, .limited: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .calendars, .reminders:
            switch EKEventStore.authorizationStatus(for: self == .calendars ? .event : .reminder) {
            case .fullAccess: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .automation:
            return .unknown
        }
    }

    /// Shows the system prompt when one is available; otherwise opens System Settings.
    @MainActor
    func request() async {
        switch (self, status) {
        case (.accessibility, _):
            NSWorkspace.shared.open(settingsURL)
        case (.contacts, .notDetermined):
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        case (.calendars, .notDetermined):
            _ = await AgendaStore.shared.ensureAccess(to: .event)
        case (.reminders, .notDetermined):
            _ = await AgendaStore.shared.ensureAccess(to: .reminder)
        case (.screenRecording, _):
            if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(settingsURL) }
        default:
            NSWorkspace.shared.open(settingsURL)
        }
    }
}

struct PermissionsSettingsView: View {
    var body: some View {
        SettingsForm(pane: .permissions) {
            Section {
                ForEach(AppPermission.visibleCases) { PermissionRow(permission: $0) }
            } footer: {
                SettingsFooter("Every permission is optional. Features that need one ask when you first use them, and everything stays on this Mac.")
            }
        }
    }
}

/// One permission with its status and a button to grant it. Refreshes when the app becomes active.
struct PermissionRow: View {
    let permission: AppPermission
    @State private var status: AppPermission.Status = .unknown

    var body: some View {
        HStack(spacing: 10) {
            SettingsIcon(symbolName: permission.symbolName, tint: permission.tint, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(permission.title)
                Text(permission.purpose).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch status {
            case .granted:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
                    .font(.callout)
            case .notDetermined, .denied:
                Button(status == .notDetermined ? "Allow…" : "Open Settings…") {
                    Task {
                        await permission.request()
                        status = permission.status
                    }
                }
            case .unknown:
                Button("Open Settings…") { NSWorkspace.shared.open(permission.settingsURL) }
            }
        }
        .onAppear { status = permission.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = permission.status
        }
    }
}
