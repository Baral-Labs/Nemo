import Foundation
import Testing
@testable import NemoCore

@Suite struct ScopeTests {
    let keywords = ["files": "f", "contacts": "C", "web": ""]

    @Test func intentScopesAreUniqueAndExcludeShell() {
        let ids = SearchScope.intentScopes.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(!ids.contains(SearchScope.shell.id))
        #expect(!ids.contains(SearchScope.menus.id))
    }

    @Test func keywordWithSpaceEntersScope() throws {
        let match = try #require(ScopeKeyword.match("f budget 2024", keywords: keywords))
        #expect(match.scopeID == "files")
        #expect(match.remainder == "budget 2024")
    }

    @Test func keywordIsCaseInsensitive() {
        #expect(ScopeKeyword.match("c ", keywords: keywords)?.scopeID == "contacts")
        #expect(ScopeKeyword.match("F x", keywords: keywords)?.scopeID == "files")
    }

    @Test(arguments: ["f", "finder", "fx budget", " f budget", "budget f x", "w x"])
    func nonKeywordsDoNotMatch(_ query: String) {
        #expect(ScopeKeyword.match(query, keywords: keywords) == nil)
    }

    @Test func exactKeywordForTab() {
        #expect(ScopeKeyword.exact("f", keywords: keywords) == "files")
        #expect(ScopeKeyword.exact(" C ", keywords: keywords) == "contacts")
        #expect(ScopeKeyword.exact("fi", keywords: keywords) == nil)
        #expect(ScopeKeyword.exact("", keywords: keywords) == nil)
        #expect(ScopeKeyword.exact("f x", keywords: keywords) == nil)
    }

    @Test func scopeItemsEnterScope() {
        #expect(SearchScope.files.searchItem.target == .scope(id: "files"))
        #expect(SearchScope.files.fallbackItem(for: "tax").target == .scope(id: "files", query: "tax"))
        #expect(SearchScope.files.fallbackItem(for: "tax").title == "Search Files for “tax”")
    }

    @Test func deepLinkScope() {
        #expect(DeepLink(url: URL(string: "nemo://search?scope=Files&q=tax")!) == .search(query: "tax", scope: "files"))
        #expect(DeepLink(url: URL(string: "nemo://search?scope=&q=tax")!) == .search(query: "tax"))
    }
}

@Suite struct WebSearchTests {
    @Test func fillEncodesQuery() {
        #expect(WebSearchEngine.google.url(for: "swift & c++ #1") == "https://www.google.com/search?q=swift%20%26%20c%2B%2B%20%231")
        #expect(WebSearchEngine.duckDuckGo.url(for: " café ") == "https://duckduckgo.com/?q=caf%C3%A9")
    }

    @Test func unknownEngineFallsBackToGoogle() {
        #expect(WebSearchEngine.named("nope") == .google)
        #expect(WebSearchEngine.named("kagi") == .kagi)
    }

    @Test(arguments: [
        ("apple.com", "https://apple.com"),
        ("github.com/vktt/SuperSpot", "https://github.com/vktt/SuperSpot"),
        ("https://example.org/a?b=c", "https://example.org/a?b=c"),
        ("localhost:3000", "http://localhost:3000"),
        ("192.168.1.1", "http://192.168.1.1"),
    ])
    func recognizesURLs(_ text: String, _ expected: String) {
        #expect(WebSearch.url(from: text)?.absoluteString == expected)
    }

    @Test(arguments: ["hello world", "budget.2024", "1.5", "foo", "x.y1", "localhost", "a..b"])
    func rejectsNonURLs(_ text: String) {
        #expect(WebSearch.url(from: text) == nil)
    }
}
