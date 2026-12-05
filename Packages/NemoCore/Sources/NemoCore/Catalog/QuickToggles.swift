import Foundation

/// Parses `networksetup` output for the Wi-Fi quick toggle.
public enum NetworkSetupOutput {
    /// The Wi-Fi device (`en0`) from `networksetup -listallhardwareports`.
    public static func wifiDevice(fromHardwarePorts output: String) -> String? {
        var isWiFi = false
        for line in output.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Hardware Port:") {
                let name = line.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces)
                isWiFi = name == "Wi-Fi" || name == "AirPort"
            } else if isWiFi, line.hasPrefix("Device:") {
                let device = line.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
                return device.isEmpty ? nil : device
            }
        }
        return nil
    }

    /// Whether `networksetup -getairportpower <device>` reports the radio as on (`nil` when unrecognized).
    public static func isPowerOn(_ output: String) -> Bool? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(": On") { return true }
        if trimmed.hasSuffix(": Off") { return false }
        return nil
    }
}

/// Reads Finder's "show hidden files" default (`defaults read com.apple.finder AppleShowAllFiles`).
public enum FinderDefaults {
    public static func showsHiddenFiles(_ output: String) -> Bool {
        switch output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "yes", "true": true
        default: false
        }
    }
}
