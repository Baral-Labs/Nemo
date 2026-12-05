import AppKit
import NemoAI
import NemoAgent

/// Context a user can attach to a chat message. Each one is gathered only when picked and shown as a removable chip.
enum ChatContext: String, CaseIterable, Identifiable {
    case frontApp, selection, browserPage, screenText

    var id: String { rawValue }

    var title: String {
        switch self {
        case .frontApp: "Front App"
        case .selection: "Selected Text"
        case .browserPage: "Current Browser Page"
        case .screenText: "Text From Screen…"
        }
    }

    var symbol: String {
        switch self {
        case .frontApp: "macwindow"
        case .selection: "text.cursor"
        case .browserPage: "safari"
        case .screenText: "text.viewfinder"
        }
    }
}

@MainActor
enum ContextGatherer {
    private static let maxLength = 20_000

    static func gather(_ context: ChatContext) async throws -> AIAttachment {
        switch context {
        case .frontApp: try frontApp()
        case .selection: try await selection()
        case .browserPage: try await browserPage()
        case .screenText: try await screenText()
        }
    }

    private static func frontApp() throws -> AIAttachment {
        guard let app = MenuBarService.shared.targetApp, let name = app.localizedName else {
            throw ToolError("No other app is in front.")
        }
        var lines = ["App: \(name)"]
        if let bundle = app.bundleIdentifier { lines.append("Bundle identifier: \(bundle)") }
        return .text(lines.joined(separator: "\n"), name: "Front app: \(name)")
    }

    private static func selection() async throws -> AIAttachment {
        guard PasteSimulator.canReadAccessibility else {
            throw ToolError("Allow Nemo in Privacy & Security › Accessibility to read selected text.")
        }
        // The ⌘C fallback would hit Nemo's own window here, so only Accessibility is used.
        guard let text = await SelectionReader.selectedText(in: MenuBarService.shared.targetApp, copyFallback: false),
              !text.isEmpty else {
            throw ToolError("No selected text found. Some apps don't expose their selection; copy it and paste it instead.")
        }
        return .text(capped(text, to: maxLength), name: "Selected text")
    }

    private static func browserPage() async throws -> AIAttachment {
        guard let tab = await BrowserTabsService.shared.activeTab(preferring: MenuBarService.shared.targetApp?.bundleIdentifier) else {
            throw ToolError("No accessible browser tab. Enable your browser in Nemo Settings › Web › Browser Access, then allow Automation in System Settings if prompted.")
        }
        let text = try await pageText(of: tab)
        let title = tab.title.isEmpty ? tab.url : tab.title
        let body = "\(title)\n\(tab.url)\n\n" + (text.isEmpty ? "(The page has no readable text.)" : text)
        return .text(body, name: "Browser tab: \(title)")
    }

    private static func screenText() async throws -> AIAttachment {
        guard let text = await ScreenTools.captureTextString() else { throw CancellationError() }
        guard !text.isEmpty else { throw ToolError("No text found in that area.") }
        return .text(capped(text, to: maxLength), name: "Screen text")
    }
}
