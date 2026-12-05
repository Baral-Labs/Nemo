import Foundation

/// Naming and filtering rules for System Settings panes (ExtensionKit `.appex` bundles).
public enum SystemSettingsCatalog {
    public static let extensionPoint = "com.apple.Settings.extension.ui"

    /// Panes whose bundles carry no usable display name.
    static let titleOverrides: [String: String] = [
        "com.apple.Battery-Settings.extension": "Battery",
        "com.apple.systempreferences.AppleIDSettings": "Apple Account",
        "com.apple.BluetoothSettings": "Bluetooth",
        "com.apple.HeadphoneSettings": "Headphones",
        "com.apple.settings.Storage": "Storage",
        "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension": "VPN",
        "com.apple.Touch-ID-Settings.extension": "Touch ID & Password",
        "com.apple.Wallpaper-Settings.extension": "Wallpaper",
        "com.apple.SecurityImprovements-Settings.extension": "Background Security Improvements",
        "com.apple.wifi-settings-extension": "Wi-Fi",
    ]

    /// Extra search terms for panes people often look up by another name.
    static let extraKeywords: [String: [String]] = [
        "com.apple.Battery-Settings.extension": ["energy", "power"],
        "com.apple.wifi-settings-extension": ["wifi", "wireless", "network"],
        "com.apple.Displays-Settings.extension": ["monitor", "resolution", "night shift"],
        "com.apple.Desktop-Settings.extension": ["dock", "mission control", "hot corners"],
        "com.apple.ControlCenter-Settings.extension": ["control center", "menu bar"],
        "com.apple.Keyboard-Settings.extension": ["shortcuts", "input sources"],
        "com.apple.settings.PrivacySecurity.extension": ["permissions", "accessibility", "full disk access"],
        "com.apple.Lock-Screen-Settings.extension": ["screen saver", "password"],
        "com.apple.Users-Groups-Settings.extension": ["accounts", "login"],
    ]

    static let excludedBundleIDs: Set<String> = [
        "com.apple.FollowUpSettings.FollowUpSettingsExtension",
    ]

    public static func shouldInclude(bundleID: String, allowsURLScheme: Bool) -> Bool {
        guard allowsURLScheme, !bundleID.isEmpty, !excludedBundleIDs.contains(bundleID) else { return false }
        let lower = bundleID.lowercased()
        return !lower.contains("intents") && !lower.contains("widget")
    }

    /// Picks a human title, preferring localized names and falling back to a cleaned bundle name.
    public static func title(bundleID: String, candidates: [String?]) -> String? {
        if let override = titleOverrides[bundleID] { return override }
        let names = candidates.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let name = names.first(where: { !looksLikeIdentifier($0) }) { return name }
        guard let raw = names.first else { return nil }
        let cleaned = cleanPaneName(raw)
        return cleaned.count >= 2 ? cleaned : nil
    }

    public static func keywords(bundleID: String, legacyBundleIDs: [String]) -> [String] {
        var seen: Set<String> = []
        let legacyNames = legacyBundleIDs.compactMap { id -> String? in
            guard let last = id.split(separator: ".").last else { return nil }
            let name = cleanPaneName(String(last)).lowercased()
            return name.count >= 3 ? name : nil
        }
        // Raw reverse-DNS IDs are not searchable: fuzzy matching across them
        // produced junk hits (e.g. "saf" → com.apple.preferences.FamilySharingPrefPane).
        return (["system settings", "preferences"] + (extraKeywords[bundleID] ?? []) + legacyNames)
            .filter { seen.insert($0).inserted }
    }

    public static func url(bundleID: String) -> String {
        "x-apple.systempreferences:\(bundleID)"
    }

    /// "DateAndTime Extension" → "Date And Time", "PowerPreferences" → "Power Preferences".
    public static func cleanPaneName(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: ".appex", with: "")
        for suffix in ["PrefPane", "Pane", "Pref", "SettingsExtension", "Settings", "Extension", "Ext", "Intents"] {
            s = s.trimmingCharacters(in: .whitespaces)
            if s.hasSuffix(suffix), s.count > suffix.count {
                s.removeLast(suffix.count)
            }
        }
        s = s.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        s = s.replacingOccurrences(of: "([A-Z]+)([A-Z][a-z])", with: "$1 $2", options: .regularExpression)
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func looksLikeIdentifier(_ name: String) -> Bool {
        if name.contains(" ") { return false }
        if ["Extension", "Settings", "Ext", "Preferences", "Pane"].contains(where: { name.hasSuffix($0) && name != $0 }) {
            return true
        }
        // CamelCase words like "UsersGroups" or "LockScreen".
        return name.range(of: "[a-z][A-Z]", options: .regularExpression) != nil
    }
}
