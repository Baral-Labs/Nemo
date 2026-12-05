import Foundation
import Testing
@testable import NemoCore

@Suite("SearchEngine")
struct SearchEngineTests {
    let now = Date(timeIntervalSince1970: 1_778_976_000)

    let items: [SearchItem] = [
        SearchItem(stableKey: "app:/Applications/Safari.app", title: "Safari", subtype: .app,
                   target: .application(path: "/Applications/Safari.app")),
        SearchItem(stableKey: "app:/Applications/Visual Studio Code.app", title: "Visual Studio Code", subtype: .app,
                   alternateNames: ["Code"], target: .application(path: "/Applications/Visual Studio Code.app")),
        SearchItem(stableKey: "settings:com.apple.Wi-Fi-Settings.extension", title: "Wi-Fi", subtitle: "System Settings",
                   subtype: .systemCommand, keywords: ["network", "wireless"],
                   target: .url("x-apple.systempreferences:com.apple.Wi-Fi-Settings.extension")),
        SearchItem(stableKey: "system:sleep", title: "Sleep", subtitle: "Put the Mac to sleep",
                   subtype: .systemCommand, keywords: ["power", "suspend"], target: .command(id: "sleep")),
    ]

    @Test func findsByTitlePrefix() {
        #expect(SearchEngine.search("saf", in: items, now: now).first?.item.title == "Safari")
    }

    @Test func findsByInitialsAndAlternateName() {
        #expect(SearchEngine.search("vsc", in: items, now: now).first?.item.title == "Visual Studio Code")
        #expect(SearchEngine.search("code", in: items, now: now).first?.item.title == "Visual Studio Code")
    }

    @Test func findsByKeyword() {
        let results = SearchEngine.search("wireless", in: items, now: now)
        #expect(results.map(\.item.title) == ["Wi-Fi"])
    }

    @Test func aliasMatchesExactly() {
        let aliases = ["system:sleep": "zz"]
        let result = SearchEngine.search("zz", in: items, aliases: aliases, now: now).first
        #expect(result?.item.title == "Sleep")
        #expect(result?.ranking?.matchKind == .aliasExact)
    }

    @Test func emptyQueryShowsRecents() {
        var state = RankingState()
        state.recordLaunch(stableKey: "system:sleep", query: "sl", now: now)
        state.recordLaunch(stableKey: "app:/Applications/Safari.app", query: "sa", now: now)
        state.recordLaunch(stableKey: "app:/Applications/Safari.app", query: "sa", now: now)
        #expect(SearchEngine.search("  ", in: items, state: state, now: now, limit: 5).map(\.item.title) == ["Safari", "Sleep"])
    }

    @Test func noMatchReturnsEmpty() {
        #expect(SearchEngine.search("qqqq", in: items, now: now).isEmpty)
    }

    @Test func aliasStoreTrimsAndClears() {
        var store = AliasStore()
        store["k"] = "  gh "
        #expect(store["k"] == "gh")
        store["k"] = "   "
        #expect(store.aliases.isEmpty)
    }
}
