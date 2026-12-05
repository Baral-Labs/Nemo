import Testing
@testable import NemoCore

@Suite("SystemSettingsCatalog")
struct SystemSettingsCatalogTests {
    @Test(arguments: [
        ("DateAndTime Extension", "Date And Time"),
        ("PowerPreferences", "Power Preferences"),
        ("TimeMachineSettings", "Time Machine"),
        ("DisplaysExt", "Displays"),
        ("SoftwareUpdateSettingsExtension", "Software Update"),
        ("UsersGroups", "Users Groups"),
        ("FamilySharingPrefPane", "Family Sharing"),
    ])
    func cleansPaneNames(raw: String, expected: String) {
        #expect(SystemSettingsCatalog.cleanPaneName(raw) == expected)
    }

    @Test func keywordsUseReadableLegacyNames() {
        let keywords = SystemSettingsCatalog.keywords(
            bundleID: "x",
            legacyBundleIDs: ["com.apple.preference.battery", "com.apple.preferences.EnergySaverPrefPane"]
        )
        #expect(keywords == ["system settings", "preferences", "battery", "energy saver"])
        #expect(!keywords.contains { $0.contains("com.apple") })
    }

    @Test func prefersLocalizedName() {
        #expect(SystemSettingsCatalog.title(bundleID: "x", candidates: ["Desktop & Dock", "DesktopSettings"]) == "Desktop & Dock")
        #expect(SystemSettingsCatalog.title(bundleID: "x", candidates: [nil, "", "Users & Groups"]) == "Users & Groups")
    }

    @Test func fallsBackToCleanedIdentifier() {
        #expect(SystemSettingsCatalog.title(bundleID: "x", candidates: [nil, "TimeMachineSettings"]) == "Time Machine")
        #expect(SystemSettingsCatalog.title(bundleID: "x", candidates: [nil, nil]) == nil)
    }

    @Test func overridesWin() {
        #expect(SystemSettingsCatalog.title(bundleID: "com.apple.Battery-Settings.extension", candidates: ["PowerPreferences"]) == "Battery")
    }

    @Test func filtersPanes() {
        #expect(SystemSettingsCatalog.shouldInclude(bundleID: "com.apple.Sound-Settings.extension", allowsURLScheme: true))
        #expect(!SystemSettingsCatalog.shouldInclude(bundleID: "com.apple.Home.PrivacySettingsExtension", allowsURLScheme: false))
        #expect(!SystemSettingsCatalog.shouldInclude(bundleID: "com.apple.foo.intents", allowsURLScheme: true))
    }
}

@Suite("SystemCommand")
struct SystemCommandTests {
    @Test func destructiveCommandsConfirm() {
        #expect(SystemCommand.restart.confirmationMessage != nil)
        #expect(SystemCommand.shutDown.confirmationMessage != nil)
        #expect(SystemCommand.logOut.confirmationMessage != nil)
        #expect(SystemCommand.sleep.confirmationMessage == nil)
    }

    @Test func stableKeysAreUnique() {
        let keys = SystemCommand.allCases.map(\.stableKey)
        #expect(Set(keys).count == keys.count)
    }

    @Test func searchableByKeyword() {
        let items = SystemCommand.allCases.map(\.searchItem)
        #expect(SearchEngine.search("reboot", in: items).first?.item.title == "Restart")
        #expect(SearchEngine.search("dark mode", in: items).first?.item.title == "Toggle System Appearance")
    }
}

@Suite("FinderContext")
struct FinderContextTests {
    @Test func parsesFolderAndSelection() {
        let context = FinderContext(scriptOutput: "/Users/me/Projects/\n/Users/me/Projects/app/\n/Users/me/Projects/notes.md\n")
        #expect(context == FinderContext(selection: ["/Users/me/Projects/app", "/Users/me/Projects/notes.md"], folder: "/Users/me/Projects"))
    }

    @Test func emptyOutputIsNil() {
        #expect(FinderContext(scriptOutput: "\n") == nil)
    }

    @Test func rootStaysRoot() {
        #expect(FinderContext(scriptOutput: "/\n")?.folder == "/")
    }

    @Test func workingFolderPrefersSingleSelectedFolder() {
        let context = FinderContext(selection: ["/a/b"], folder: "/a")
        #expect(context.workingFolder { $0 == "/a/b" } == "/a/b")
        #expect(context.workingFolder { _ in false } == "/a")
        let multiple = FinderContext(selection: ["/a/b", "/a/c"], folder: "/a")
        #expect(multiple.workingFolder { _ in true } == "/a")
    }

    @Test func copyablePathsFallBackToFolder() {
        #expect(FinderContext(selection: [], folder: "/a").copyablePaths == ["/a"])
        #expect(FinderContext(selection: ["/a/x", "/a/y"], folder: "/a").copyablePaths == ["/a/x", "/a/y"])
    }

    @Test func untitledNamesAreUnique() {
        #expect(FinderContext.untitledFileName(in: []) == "untitled.txt")
        #expect(FinderContext.untitledFileName(in: ["untitled.txt", "untitled 2.txt"]) == "untitled 3.txt")
    }

    @Test func finderCommandsAreSearchable() {
        let items = SystemCommand.allCases.map(\.searchItem)
        #expect(SearchEngine.search("terminal here", in: items).first?.item.title == "Open Terminal Here")
        #expect(SearchEngine.search("vscode", in: items).first?.item.title == "Open in Code Editor")
    }
}

@Suite("FrontContext")
struct FrontContextTests {
    @Test func browserCopiesURLAndMarkdown() {
        let context = FrontContext.browser(url: "https://example.com/a b)", title: "Docs [v2]")
        #expect(context.copyText == "https://example.com/a b)")
        #expect(context.markdownLink == "[Docs \\[v2\\]](https://example.com/a%20b%29)")
        #expect(context.workingFolder { _ in true } == nil)
        #expect(FrontContext.browser(url: "https://x.io", title: "").markdownLink == "[https://x.io](https://x.io)")
    }

    @Test func finderUsesSelectionOrFolder() {
        let context = FrontContext.finder(FinderContext(selection: ["/a/one.txt", "/a/two.txt"], folder: "/a"))
        #expect(context.copyText == "/a/one.txt\n/a/two.txt")
        #expect(context.markdownLink == "[one.txt](file:///a/one.txt)\n[two.txt](file:///a/two.txt)")
        #expect(context.summary == "2 paths")
    }

    @Test func documentFolderIsParent() {
        let context = FrontContext.document(path: "/Users/me/notes/todo.md")
        #expect(context.copyText == "/Users/me/notes/todo.md")
        #expect(context.workingFolder { _ in false } == "/Users/me/notes")
        #expect(context.workingFolder { _ in true } == "/Users/me/notes/todo.md")
    }

    @Test func axDocumentParsing() {
        #expect(FrontContext.documentPath(fromAXDocument: "file:///Users/me/My%20Doc.pdf") == "/Users/me/My Doc.pdf")
        #expect(FrontContext.documentPath(fromAXDocument: "file:///Users/me/Folder/") == "/Users/me/Folder")
        #expect(FrontContext.documentPath(fromAXDocument: "/tmp/x.txt") == "/tmp/x.txt")
        #expect(FrontContext.documentPath(fromAXDocument: "https://example.com") == nil)
    }

    @Test func activeTabParsing() {
        let parsed = BrowserTabScript.parseActiveTab("https://a.com\u{1F}A Title\n")
        #expect(parsed?.url == "https://a.com")
        #expect(parsed?.title == "A Title")
        #expect(BrowserTabScript.parseActiveTab("") == nil)
        #expect(BrowserTabScript.parseActiveTab("chrome://newtab\u{1F}New Tab") == nil)
        let safari = BrowserDefinition.all.first { $0.id == "safari" }!
        #expect(BrowserTabScript.activeTabScript(for: safari)?.contains("current tab of front window") == true)
        let firefox = BrowserDefinition.all.first { $0.id == "firefox" }!
        #expect(BrowserTabScript.activeTabScript(for: firefox) == nil)
    }
}
