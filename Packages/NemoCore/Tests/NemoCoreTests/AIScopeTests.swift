import Testing
@testable import NemoCore

struct AIScopeTests {
    @Test func aiScopeUsesVerbForFallback() {
        let scope = SearchScope.ai
        #expect(scope.defaultKeyword == "ai")
        #expect(scope.offersFallback)
        #expect(scope.searchItem.title == "Ask AI")
        #expect(scope.fallbackItem(for: "what is 2+2").title == "Ask AI “what is 2+2”")
        #expect(scope.fallbackItem(for: "x").stableKey == "fallback.scope.ai")
    }

    @Test func scopesWithoutVerbKeepSearchPhrasing() {
        #expect(SearchScope.files.searchItem.title == "Search Files")
        #expect(SearchScope.files.fallbackItem(for: "q").title == "Search Files for “q”")
    }
}
