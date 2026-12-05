import Testing
@testable import NemoCore

@Suite("MenuShortcut")
struct MenuShortcutTests {
    @Test func commandIsImpliedUnlessNoCommandBit() {
        #expect(MenuShortcut.format(character: "n", modifiers: 0) == "⌘N")
        #expect(MenuShortcut.format(character: "N", modifiers: 1) == "⇧⌘N")
        #expect(MenuShortcut.format(character: "f", modifiers: 2 | 4) == "⌃⌥⌘F")
        #expect(MenuShortcut.format(character: "a", modifiers: 8 | 4) == "⌃A")
    }

    @Test func specialKeys() {
        #expect(MenuShortcut.format(character: "\u{8}", modifiers: 0) == "⌘⌫")
        #expect(MenuShortcut.format(character: "\u{F702}", modifiers: 2) == "⌥⌘←")
        #expect(MenuShortcut.format(character: "\u{F704}", modifiers: 8) == "F1")
        #expect(MenuShortcut.format(character: "", modifiers: 0, virtualKey: 36) == "⌘↩")
        #expect(MenuShortcut.format(character: nil, modifiers: 8, glyph: 0x1B) == "⎋")
        #expect(MenuShortcut.format(character: nil, modifiers: 0) == nil)
    }
}

@Suite("MenuSearch")
struct MenuSearchTests {
    let items = [
        MenuItem(path: ["File"], title: "New Window", shortcut: "⌘N", order: 0),
        MenuItem(path: ["File"], title: "Close Window", shortcut: "⌘W", isEnabled: false, order: 1),
        MenuItem(path: ["View", "Sidebar"], title: "Show Sidebar", order: 2),
        MenuItem(path: ["Window"], title: "Minimize", shortcut: "⌘M", order: 3),
    ]

    @Test func emptyQueryKeepsMenuOrderWithDisabledLast() {
        #expect(MenuSearch.filter(items, query: " ").map(\.title) == ["New Window", "Show Sidebar", "Minimize", "Close Window"])
    }

    @Test func matchesTitleThenPath() {
        #expect(MenuSearch.filter(items, query: "sidebar").first?.title == "Show Sidebar")
        #expect(MenuSearch.filter(items, query: "window").map(\.title) == ["New Window", "Minimize", "Close Window"])
        #expect(MenuSearch.filter(items, query: "zzz").isEmpty)
    }

    @Test func fullPathAndKey() {
        #expect(items[2].fullPath == "View › Sidebar › Show Sidebar")
        #expect(items[2].pathText == "View › Sidebar")
        #expect(items[0].stableKey(bundleID: "com.apple.Safari") == "menu:com.apple.Safari:File › New Window")
    }
}
