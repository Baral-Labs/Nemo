import Foundation
import NemoCore

/// Where screenshots are looked for.
enum ScreenshotFolder {
    /// macOS's own screenshot location (`com.apple.screencapture` `location`), else the Desktop.
    static var systemDefault: URL {
        if let location = CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString) as? String,
           !location.isEmpty {
            return URL(filePath: (location as NSString).expandingTildeInPath, directoryHint: .isDirectory)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSHomeDirectory()).appending(path: "Desktop", directoryHint: .isDirectory)
    }

    /// The folder chosen in Settings, if any.
    static var custom: URL? {
        guard let path = UserDefaults.standard.string(forKey: Preferences.Key.screenshotFolder), !path.isEmpty else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    static var current: URL { custom ?? systemDefault }
}
