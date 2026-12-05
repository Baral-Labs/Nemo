import Foundation

/// Built-in commands. Execution is platform-specific; this is the shared catalog.
public enum SystemCommand: String, CaseIterable, Sendable {
    case sleep
    case lockScreen = "lock-screen"
    case restart
    case shutDown = "shut-down"
    case logOut = "log-out"
    case emptyTrash = "empty-trash"
    case toggleDarkMode = "toggle-dark-mode"
    case toggleWiFi = "toggle-wifi"
    case toggleBluetooth = "toggle-bluetooth"
    case toggleHiddenFiles = "toggle-hidden-files"
    case toggleFocus = "toggle-focus"
    case finderTerminal = "finder-open-terminal"
    case finderEditor = "finder-open-editor"
    case finderCopyPath = "finder-copy-path"
    case finderNewFile = "finder-new-file"
    case copyMarkdownLink = "copy-markdown-link"
    case pickColor = "pick-color"
    case captureText = "capture-text"
    case aiChat = "ai-chat"
    case openSettings = "nemo-settings"
    case quit = "nemo-quit"

    public var title: String {
        switch self {
        case .sleep: "Sleep"
        case .lockScreen: "Lock Screen"
        case .restart: "Restart"
        case .shutDown: "Shut Down"
        case .logOut: "Log Out"
        case .emptyTrash: "Empty Trash"
        case .toggleDarkMode: "Toggle System Appearance"
        case .toggleWiFi: "Toggle Wi-Fi"
        case .toggleBluetooth: "Toggle Bluetooth"
        case .toggleHiddenFiles: "Toggle Hidden Files in Finder"
        case .toggleFocus: "Toggle Do Not Disturb"
        case .finderTerminal: "Open Terminal Here"
        case .finderEditor: "Open in Code Editor"
        case .finderCopyPath: "Copy Current Link or Path"
        case .finderNewFile: "New File Here"
        case .copyMarkdownLink: "Copy as Markdown Link"
        case .pickColor: "Pick Color"
        case .captureText: "Copy Text from Screen"
        case .aiChat: "AI Chat"
        case .openSettings: "Nemo Settings"
        case .quit: "Quit Nemo"
        }
    }

    public var subtitle: String {
        switch self {
        case .openSettings, .quit: "Nemo"
        case .finderTerminal, .finderEditor, .finderNewFile: "Current Folder"
        case .finderCopyPath, .copyMarkdownLink: "Front App"
        case .pickColor, .captureText: "Tools"
        case .aiChat: "AI"
        case .toggleWiFi, .toggleBluetooth, .toggleHiddenFiles, .toggleFocus: "Quick Toggle"
        default: "System"
        }
    }

    public var keywords: [String] {
        switch self {
        case .sleep: ["suspend", "power"]
        case .lockScreen: ["lock"]
        case .restart: ["reboot", "power"]
        case .shutDown: ["power off", "turn off"]
        case .logOut: ["sign out"]
        case .emptyTrash: ["bin", "delete"]
        case .toggleDarkMode: ["dark mode", "light mode", "theme"]
        case .toggleWiFi: ["wifi", "wireless", "network", "airport", "internet"]
        case .toggleBluetooth: ["bt", "wireless", "airpods", "headphones"]
        case .toggleHiddenFiles: ["finder", "dotfiles", "show hidden", "invisible"]
        case .toggleFocus: ["dnd", "focus", "notifications", "silence", "quiet"]
        case .finderTerminal: ["finder", "shell", "cd", "iterm", "folder"]
        case .finderEditor: ["finder", "vscode", "code", "cursor", "zed", "folder"]
        case .finderCopyPath: ["finder", "selection", "folder", "pwd", "url", "tab", "browser", "document", "file", "copy path"]
        case .copyMarkdownLink: ["url", "tab", "browser", "md", "link", "title"]
        case .finderNewFile: ["finder", "create", "touch", "text file"]
        case .pickColor: ["color picker", "eyedropper", "hex", "colour", "sample"]
        case .captureText: ["ocr", "screenshot", "recognize", "extract text", "scan"]
        case .aiChat: ["chat", "assistant", "llm", "gpt", "claude", "gemini", "copilot", "conversation", "history"]
        case .openSettings: ["preferences", "configure"]
        case .quit: ["exit", "close"]
        }
    }

    /// Asked before running; `nil` runs immediately.
    public var confirmationMessage: String? {
        switch self {
        case .restart: "Your Mac will restart. Make sure to save your work first."
        case .shutDown: "Your Mac will shut down. Make sure to save your work first."
        case .logOut: "You will be logged out of your current session."
        case .emptyTrash: "Items in the Trash will be permanently deleted."
        default: nil
        }
    }

    public var stableKey: String { "system:\(rawValue)" }

    public var searchItem: SearchItem {
        SearchItem(
            stableKey: stableKey,
            title: title,
            subtitle: subtitle,
            subtype: .systemCommand,
            keywords: keywords,
            target: .command(id: rawValue)
        )
    }
}
