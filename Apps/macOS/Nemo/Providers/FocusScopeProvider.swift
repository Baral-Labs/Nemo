import SwiftUI
import NemoCore

/// `focus`: start a focus session (`focus 25m`, `focus 1h`, bare `focus` for the default length) or end it
/// (`focus end`). While a session runs, "End Focus" is always the first row.
@MainActor
final class FocusScopeProvider: ScopeProvider {
    let scope = SearchScope.focus
    private let service = FocusService.shared

    private static let startKey = "focus:start"
    private static let endKey = "focus:end"
    private var pendingSeconds: TimeInterval = 25 * 60

    func search(_ query: String) async -> [ResultSection] {
        var text = query.trimmingCharacters(in: .whitespaces)
        if text.lowercased().hasPrefix("focus ") { text = String(text.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        let command = FocusCommandParser.parse(text)
        let now = Date.now
        var sections: [ResultSection] = []

        if let session = service.session, session.remaining(at: now) > 0 {
            sections.append(ResultSection("Focus", items: [
                SearchItem(stableKey: Self.endKey, title: "End Focus",
                           subtitle: "Until \(session.endsAt.formatted(date: .omitted, time: .shortened))",
                           subtype: .systemCommand, target: .command(id: Self.endKey), symbolName: "moon.zzz.fill",
                           accessory: DurationFormatter.clock(session.remaining(at: now))),
            ]))
        }

        switch command {
        case .start(let seconds):
            sections.append(ResultSection(service.isActive ? "Restart" : "Start", items: [startItem(seconds)]))
        case .startDefault:
            sections.append(ResultSection(service.isActive ? "Restart" : "Start", items: [startItem(TimeInterval(FocusSettings.defaultMinutes * 60))]))
        case .end, nil:
            break
        }

        let blocked = FocusSettings.blockedApps.count + FocusSettings.blockedSites.count
        if blocked == 0 {
            sections.append(ResultSection("Setup", items: [
                SearchItem(stableKey: "focus:settings", title: "Choose What Focus Blocks",
                           subtitle: "No apps or websites are blocked yet", subtype: .systemCommand,
                           target: .command(id: "focus:settings"), symbolName: "gearshape"),
            ]))
        }
        let denied = service.deniedBrowserNames()
        if !denied.isEmpty {
            sections.append(ResultSection("Needs Permission", items: [
                SearchItem(stableKey: "focus:automation", title: "Allow Automation for \(denied.joined(separator: ", "))",
                           subtitle: "Needed to block websites in the browser", subtype: .systemCommand,
                           target: .url(BrowserTabsService.automationSettingsURL), symbolName: "exclamationmark.lock"),
            ]))
        }
        if !service.recentlyBlocked.isEmpty {
            sections.append(ResultSection("Recently Blocked", items: service.recentlyBlocked.map {
                SearchItem(stableKey: "focus:page:\($0.id.uuidString)", title: $0.domain, subtitle: $0.url, subtype: .systemCommand,
                           target: .url($0.url), symbolName: "hand.raised")
            }))
        }
        return sections
    }

    private func startItem(_ seconds: TimeInterval) -> SearchItem {
        pendingSeconds = seconds
        return SearchItem(stableKey: Self.startKey, title: "Start \(DurationFormatter.spoken(seconds)) Focus",
                          subtitle: "Blocks the apps and websites chosen in Settings", subtype: .systemCommand,
                          target: .command(id: Self.startKey), symbolName: "moon.fill")
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        switch item.stableKey {
        case Self.startKey: service.isActive ? "Restart Focus" : "Start Focus"
        case Self.endKey: "End Focus"
        case "focus:settings": "Open Settings"
        default: nil
        }
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        switch item.stableKey {
        case Self.startKey:
            if !service.startSession(seconds: pendingSeconds) { HUD.show("Couldn't start Focus", symbol: "exclamationmark.triangle.fill") }
            context.setQuery("")
            context.refresh()
            return true
        case Self.endKey:
            service.endSession()
            context.refresh()
            return true
        case "focus:settings":
            context.close()
            service.openFocusSettings?()
            return true
        default:
            return false
        }
    }
}
