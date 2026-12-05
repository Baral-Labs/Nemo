import Foundation
import Testing
@testable import NemoCore

@Suite struct WebBangTests {
    let catalog = BangCatalog()

    private func active(_ input: String) -> (key: String, query: String)? {
        if case .active(let bang, let query) = catalog.parse(input) { return (bang.key, query) }
        return nil
    }

    @Test func bangBeforeOrAfterQuery() {
        #expect(active("!yt lofi beats")! == ("yt", "lofi beats"))
        #expect(active("lofi beats !yt ")! == ("yt", "lofi beats"))
        #expect(active("lofi !yt beats")! == ("yt", "lofi beats"))
    }

    @Test func aliasesAndCaseResolve() {
        #expect(active("!YouTube cats")?.key == "yt")
        #expect(active("!w swift")?.key == "wiki")
        #expect(active("!GM coffee")?.key == "maps")
    }

    @Test func unfinishedTokenIsSelecting() {
        #expect(catalog.parse("cats !y") == .selecting(prefix: "y", rest: "cats"))
        #expect(catalog.parse("!yt") == .selecting(prefix: "yt", rest: ""))
        #expect(catalog.parse("cats !") == .selecting(prefix: "", rest: "cats"))
    }

    @Test func unknownFinishedBangFallsBackToDuckDuckGo() throws {
        guard case .active(let bang, let query) = catalog.parse("!zzz hello world") else {
            Issue.record("expected active")
            return
        }
        #expect(bang.key == "zzz")
        #expect(query == "hello world")
        #expect(bang.url(for: query) == "https://duckduckgo.com/?q=!zzz%20hello%20world")
    }

    @Test(arguments: ["", "hello", "hello!", "wow ! cool", "!!! wow", "!a/b x"])
    func noBang(_ input: String) {
        #expect(catalog.parse(input) == .none)
    }

    @Test func bangURLEncodesQuery() throws {
        let yt = try #require(catalog.bang(named: "!yt"))
        #expect(yt.url(for: "c++ & rust") == "https://www.youtube.com/results?search_query=c%2B%2B%20%26%20rust")
        let maps = try #require(catalog.bang(named: "maps"))
        #expect(maps.url(for: "a/b") == "https://www.google.com/maps/search/a%2Fb")
    }

    @Test func scoring() throws {
        let yt = try #require(catalog.bang(named: "yt"))
        #expect(BangCatalog.score(yt, filter: "yt") == 1000)
        #expect(BangCatalog.score(yt, filter: "you") == 900)
        #expect(BangCatalog.score(yt, filter: "") == 1)
        #expect(BangCatalog.score(yt, filter: "zz") == 0)
        let mdn = try #require(catalog.bang(named: "mdn"))
        #expect(BangCatalog.score(mdn, filter: "mozilla") == 760)
        #expect(BangCatalog.score(mdn, filter: "veloper") == 620)
    }

    @Test func matchingPrefersExactThenUsageThenPopularity() {
        #expect(catalog.matching("g").first?.key == "g")
        #expect(catalog.matching("").prefix(3).map(\.key) == ["g", "ddg", "yt"])
        let now = Date(timeIntervalSince1970: 1_000_000)
        let usage = ["gh": BangUsage().recordingUse(at: now)]
        #expect(catalog.matching("", usage: usage, now: now).first?.key == "gh")
        #expect(catalog.matching("zzzz").isEmpty)
    }

    @Test func usageDecaysWithHalfLife() {
        let start = Date(timeIntervalSince1970: 0)
        let used = BangUsage().recordingUse(at: start).recordingUse(at: start)
        #expect(used.useCount == 2)
        #expect(used.score(at: start) == 2)
        #expect(abs(used.score(at: start.addingTimeInterval(BangUsage.halfLife)) - 1) < 1e-9)
        #expect(BangUsage().score(at: start) == 0)
    }

    @Test func itemTargets() throws {
        let yt = try #require(catalog.bang(named: "yt"))
        #expect(yt.pickerItem(rest: "cats").target == .scope(id: "web", query: "!yt cats"))
        #expect(yt.pickerItem().target == .scope(id: "web", query: "!yt "))
        #expect(yt.searchItem(for: "cats").stableKey == "web.bang.search.yt")
        #expect(yt.searchItem(for: "cats").title == "Search YouTube for “cats”")
    }

    @Test func builtInKeysAreUniqueAndValid() {
        let keys = WebBang.builtIn.flatMap { [$0.key] + $0.aliases }
        #expect(Set(keys).count == keys.count)
        #expect(keys.allSatisfy { WebBang.normalizeKey($0) == $0 })
        #expect(WebBang.builtIn.allSatisfy { $0.template.contains("{query}") })
    }
}

@Suite struct SearchSuggestionTests {
    @Test func openSearchFormat() {
        let body = #"["swift", ["swift", "Swift UI", "swiftui", "swift codes", ""], [], {}]"#
        let parsed = SuggestionSource.google.parse(Data(body.utf8), query: "Swift ")
        #expect(parsed == ["Swift UI", "swiftui", "swift codes"])
    }

    @Test func npmFormat() {
        let body = #"{"objects":[{"package":{"name":"react"}},{"package":{"name":"react-dom"}},{"x":1}]}"#
        #expect(SuggestionSource.npm.parse(Data(body.utf8), query: "rea") == ["react", "react-dom"])
    }

    @Test func limitAndBadData() {
        let body = #"["a", ["a1", "a2", "a3"]]"#
        #expect(SuggestionSource.duckDuckGo.parse(Data(body.utf8), query: "a", limit: 2) == ["a1", "a2"])
        #expect(SuggestionSource.google.parse(Data("nope".utf8), query: "a").isEmpty)
        #expect(SuggestionSource.npm.parse(Data(body.utf8), query: "a").isEmpty)
    }

    @Test func requestURLs() {
        #expect(SuggestionSource.google.url(for: " c++ ")?.absoluteString == "https://suggestqueries.google.com/complete/search?client=firefox&q=c%2B%2B")
        #expect(SuggestionSource.youtube.url(for: "a b")?.absoluteString.contains("ds=yt&q=a%20b") == true)
        #expect(SuggestionSource.duckDuckGo.url(for: "  ") == nil)
    }

    @Test func engineSources() {
        #expect(WebSearchEngine.google.suggestions == .google)
        #expect(WebSearchEngine.kagi.suggestions == .duckDuckGo)
        #expect(WebSearchEngine.bing.suggestions == .bing)
        #expect(WebSearchEngine.google.suggestionItem("cats").target == .url("https://www.google.com/search?q=cats"))
    }
}
