import Foundation

/// An open tab reported by a running browser.
public struct BrowserTab: Sendable, Hashable, Identifiable {
    public var browserID: String
    /// The browser's AppleScript window id (a number for Safari and Chromium browsers).
    public var windowID: String
    /// 1-based tab index within its window.
    public var index: Int
    public var isActive: Bool
    public var url: String
    public var title: String

    public init(browserID: String, windowID: String, index: Int, isActive: Bool, url: String, title: String) {
        self.browserID = browserID
        self.windowID = windowID
        self.index = index
        self.isActive = isActive
        self.url = url
        self.title = title
    }

    public var id: String { "\(BrowserTab.keyPrefix)\(browserID):\(windowID):\(index)" }

    static let keyPrefix = "tab:"

    /// The browser id encoded in a tab item's stable key.
    public static func browserID(fromKey key: String) -> String? {
        guard key.hasPrefix(keyPrefix) else { return nil }
        return key.dropFirst(keyPrefix.count).split(separator: ":", maxSplits: 1).first.map(String.init)
    }

    public func searchItem(browserName: String?) -> SearchItem {
        let link = BrowserLink(url: url, title: title, isBookmark: false, browserIDs: [browserID])
        var keywords = ["tab"]
        if let host = link.host { keywords.append(host) }
        return SearchItem(
            stableKey: id,
            title: link.displayTitle,
            subtitle: BrowserLinks.displayURL(url),
            subtype: .openTab,
            source: .browser,
            keywords: keywords,
            target: .url(url),
            sourceQualityBoost: isActive ? 20 : 0,
            accessory: browserName
        )
    }
}

/// AppleScript that lists, focuses and closes tabs in scriptable browsers.
public enum BrowserTabScript {
    static let fieldSeparator = "\u{1F}"
    static let recordSeparator = "\u{1E}"

    private enum Dialect {
        case safari
        /// Chrome-style dictionary with `active tab index`.
        case chrome
        /// Arc: tabs have `title`/`URL` but no active index.
        case arc
    }

    private static func dialect(for browser: BrowserDefinition) -> Dialect? {
        switch browser.engine {
        case .safari: .safari
        case .firefox: nil
        case .chromium: browser.id == "arc" ? .arc : .chrome
        }
    }

    public static func supportsTabs(_ browser: BrowserDefinition) -> Bool { dialect(for: browser) != nil }

    /// A script whose result is one record per tab: window id, index, active flag, URL, title.
    public static func listScript(for browser: BrowserDefinition) -> String? {
        guard let dialect = dialect(for: browser) else { return nil }
        let titleProperty = dialect == .safari ? "name" : "title"
        let activeLine = switch dialect {
        case .safari: "set ai to index of current tab of w"
        case .chrome: "set ai to active tab index of w"
        case .arc: "set ai to 0"
        }
        return """
        set fs to character id 31
        set rs to character id 30
        set out to {}
        tell application id "\(browser.bundleIdentifier)"
            repeat with w in windows
                try
                    set wid to id of w
                    set us to URL of every tab of w
                    set ns to \(titleProperty) of every tab of w
                    set ai to 0
                    try
                        \(activeLine)
                    end try
                    repeat with i from 1 to count of us
                        set u to item i of us
                        if u is missing value then set u to ""
                        set n to item i of ns
                        if n is missing value then set n to ""
                        set end of out to (wid as text) & fs & i & fs & (i = ai) & fs & u & fs & n
                    end repeat
                end try
            end repeat
        end tell
        set AppleScript's text item delimiters to rs
        return out as text
        """
    }

    public static func parse(_ output: String, browserID: String) -> [BrowserTab] {
        output.trimmingCharacters(in: .newlines)
            .components(separatedBy: recordSeparator)
            .compactMap { record in
                let fields = record.components(separatedBy: fieldSeparator)
                guard fields.count >= 5, let index = Int(fields[1]), BrowserLinks.isWebURL(fields[3]) else { return nil }
                return BrowserTab(browserID: browserID, windowID: fields[0], index: index, isActive: fields[2] == "true",
                                  url: fields[3], title: fields[4...].joined(separator: fieldSeparator))
            }
    }

    /// A script whose result is the front window's active tab: URL, then title, separated by `fieldSeparator`.
    public static func activeTabScript(for browser: BrowserDefinition) -> String? {
        guard let dialect = dialect(for: browser) else { return nil }
        let tab = dialect == .safari ? "current tab of front window" : "active tab of front window"
        let titleProperty = dialect == .safari ? "name" : "title"
        return """
        tell application id "\(browser.bundleIdentifier)"
            if (count of windows) is 0 then return ""
            set t to \(tab)
            set u to URL of t
            set n to \(titleProperty) of t
            if u is missing value then set u to ""
            if n is missing value then set n to ""
            return u & (character id 31) & n
        end tell
        """
    }

    /// Parses `activeTabScript` output into a web URL and title.
    public static func parseActiveTab(_ output: String) -> (url: String, title: String)? {
        let fields = output.trimmingCharacters(in: .newlines).components(separatedBy: fieldSeparator)
        guard let url = fields.first, BrowserLinks.isWebURL(url) else { return nil }
        return (url, fields.dropFirst().joined(separator: fieldSeparator))
    }

    /// Brings `tab` to the front.
    public static func focusScript(for tab: BrowserTab, browser: BrowserDefinition) -> String? {
        guard let dialect = dialect(for: browser) else { return nil }
        let select = switch dialect {
        case .safari: "set current tab of w to tab \(tab.index) of w"
        case .chrome: "set active tab index of w to \(tab.index)"
        case .arc: "tell tab \(tab.index) of w to select"
        }
        return """
        tell application id "\(browser.bundleIdentifier)"
            set w to window id \(windowReference(tab.windowID))
            \(select)
            set index of w to 1
            activate
        end tell
        """
    }

    public static func closeScript(for tab: BrowserTab, browser: BrowserDefinition) -> String? {
        guard dialect(for: browser) != nil else { return nil }
        return """
        tell application id "\(browser.bundleIdentifier)"
            close tab \(tab.index) of window id \(windowReference(tab.windowID))
        end tell
        """
    }

    /// The tab's visible page text, cut to `maxLength` characters in the page itself so large pages stay cheap.
    /// Safari needs "Allow JavaScript from Apple Events" (Settings › Developer); Chromium browsers need it under View › Developer.
    public static func pageTextScript(for tab: BrowserTab, browser: BrowserDefinition, maxLength: Int = 20_000) -> String? {
        guard let dialect = dialect(for: browser) else { return nil }
        let javascript = "(document.body ? document.body.innerText : '').slice(0, \(max(maxLength, 1)))"
        let target = "tab \(tab.index) of window id \(windowReference(tab.windowID))"
        let run = switch dialect {
        case .safari: "do JavaScript \"\(javascript)\" in \(target)"
        case .chrome, .arc: "tell \(target) to execute javascript \"\(javascript)\""
        }
        return """
        tell application id "\(browser.bundleIdentifier)"
            \(run)
        end tell
        """
    }

    /// Numeric ids stay numbers; anything else becomes a quoted string literal.
    static func windowReference(_ id: String) -> String {
        if Int(id) != nil { return id }
        let escaped = id.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
