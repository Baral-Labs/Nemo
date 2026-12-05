import Foundation
import NemoAI
import NemoAgent
import NemoCore

private let maxPageLength = 20_000

/// The visible text of `tab`, trimmed and capped; empty if the page has none.
func pageText(of tab: BrowserTab) async throws -> String {
    guard await MainActor.run(body: { Preferences.browserEnabled(tab.browserID) }) else {
        throw ToolError("Browser access is off. Enable this browser in Nemo Settings › Web › Browser Access.")
    }
    guard let browser = BrowserTabsService.definition(tab.browserID) else { throw ToolError("Unknown browser.") }
    guard let script = BrowserTabScript.pageTextScript(for: tab, browser: browser, maxLength: maxPageLength) else {
        throw ToolError("\(browser.name) doesn't let Nemo read page text.")
    }
    let text = try await runScript(script, app: browser.name, timeout: 10).trimmingCharacters(in: .whitespacesAndNewlines)
    guard await MainActor.run(body: { Preferences.browserEnabled(tab.browserID) }) else {
        throw ToolError("Browser access was turned off while reading the page.")
    }
    return capped(text, to: maxPageLength)
}

/// The open tabs, refreshed; `denied` lists browsers that refused Automation access and `preferred` is the
/// bundle id of the app the user was just in.
@MainActor
private func currentTabs() async -> (tabs: [BrowserTab], denied: [BrowserDefinition], preferred: String?) {
    let service = BrowserTabsService.shared
    await service.refresh()
    return (service.tabs, service.deniedBrowsers, MenuBarService.shared.targetApp?.bundleIdentifier)
}

struct ListBrowserTabsTool: AgentTool {
    let name = "list_browser_tabs"
    let title = "List Browser Tabs"
    let description = "Lists the tabs open in the user's running browsers (Safari, Chrome and other Chromium browsers) with their titles and URLs. The active tab of each window is marked."
    let risk = ToolRisk.read
    let untrustedOutput = true

    func run(_ arguments: JSONValue) async throws -> String {
        let current = await currentTabs()
        var lines = current.tabs.map { tab -> String in
            let browser = BrowserTabsService.definition(tab.browserID)?.name ?? tab.browserID
            return "- \(tab.isActive ? "(active) " : "")\(tab.title.isEmpty ? "Untitled" : tab.title) — \(tab.url) [\(browser), window \(tab.windowID), tab \(tab.index)]"
        }
        if lines.isEmpty { lines = ["No accessible browser tabs. Enable your browser in Nemo Settings › Web › Browser Access, then allow Automation in System Settings if prompted."] }
        for browser in current.denied {
            lines.append("Nemo isn't allowed to control \(browser.name). Allow it in System Settings › Privacy & Security › Automation.")
        }
        return lines.joined(separator: "\n")
    }
}

struct ReadBrowserTabTool: AgentTool {
    let name = "read_browser_tab"
    let title = "Read Browser Tab"
    let description = "Reads the visible text of a browser tab. Without arguments it reads the active tab of the browser the user was just in; otherwise pass the browser, window and tab from list_browser_tabs. Long pages are truncated."
    let risk = ToolRisk.read
    let untrustedOutput = true
    var parameters: JSONValue {
        toolSchema([
            "browser": stringProperty("Browser name, like Safari or Google Chrome. Omit to use the active tab."),
            "window": stringProperty("The window id from list_browser_tabs."),
            "tab": numberProperty("The tab number from list_browser_tabs (1-based)."),
        ])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let current = await currentTabs()
        let tab = try resolve(arguments, in: current.tabs, preferring: current.preferred)
        let text = try await pageText(of: tab)
        let header = "# \(tab.title.isEmpty ? "Untitled" : tab.title)\n\(tab.url)\n\n"
        return header + (text.isEmpty ? "(The page has no readable text.)" : text)
    }

    private func resolve(_ arguments: JSONValue, in tabs: [BrowserTab], preferring preferred: String?) throws -> BrowserTab {
        guard !tabs.isEmpty else { throw ToolError("No accessible browser tabs. Enable your browser in Nemo Settings › Web › Browser Access, then allow Automation in System Settings if prompted.") }
        let browserName = arguments.optionalString("browser")?.lowercased()
        let candidates = tabs.filter { tab in
            guard let browserName else { return true }
            let name = BrowserTabsService.definition(tab.browserID)?.name.lowercased() ?? tab.browserID
            return name.contains(browserName) || tab.browserID.lowercased() == browserName
        }
        if let window = arguments.optionalString("window"), let index = arguments["tab"]?.int {
            guard let match = candidates.first(where: { $0.windowID == window && $0.index == index }) else {
                throw ToolError("No such tab. Use list_browser_tabs to see window and tab numbers.")
            }
            return match
        }
        let active = candidates.filter(\.isActive)
        guard let tab = active.first(where: { BrowserTabsService.definition($0.browserID)?.bundleIdentifier == preferred }) ?? active.first else {
            throw ToolError("No matching browser tab is open.")
        }
        return tab
    }
}
