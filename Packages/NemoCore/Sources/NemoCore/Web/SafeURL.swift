import Foundation

/// Decides which links from untrusted data (contact fields, calendar invites, clipboard text) may be handed to
/// `NSWorkspace`. A `file:` URL or an arbitrary app scheme in a shared vCard or invite could otherwise launch
/// a downloaded app or trigger an action in another app with one keystroke.
public enum SafeURL {
    public static let allowedSchemes: Set<String> = [
        "http", "https", "mailto", "tel", "sms", "facetime", "facetime-audio", "maps", "addressbook",
        "ical", "webcal", "x-apple-reminderkit", "x-apple.systempreferences",
        "zoommtg", "zoomus", "msteams", "webex", "webexteams",
    ]

    public static func isAllowedExternal(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else { return false }
        if scheme == "http" || scheme == "https" { return url.host()?.isEmpty == false }
        return true
    }

    public static func isAllowedExternal(_ string: String) -> Bool {
        URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)).map(isAllowedExternal) ?? false
    }
}
