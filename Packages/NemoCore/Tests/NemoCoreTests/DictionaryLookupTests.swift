import Testing
@testable import NemoCore

private struct MockDictionary: DefinitionProvider {
    var entries: [String: String]
    func definition(for term: String) -> String? { entries[term] }
}

@Suite struct DictionaryLookupTests {
    private let dictionary = MockDictionary(entries: [
        "serendipity": "serendipity | noun | luck",
        "e.g.": "e.g. | abbreviation | for example",
        "blank": "   \n",
    ])

    @Test func findsExactWord() {
        #expect(DictionaryLookup.lookup("serendipity", using: dictionary) == .found(word: "serendipity", definition: "serendipity | noun | luck"))
    }

    @Test func trimsWhitespace() {
        #expect(DictionaryLookup.lookup("  serendipity \n", using: dictionary).definition != nil)
    }

    @Test func emptyInputIsEmpty() {
        #expect(DictionaryLookup.lookup("   ", using: dictionary) == .empty)
        #expect(DictionaryLookup.lookup("", using: dictionary) == .empty)
    }

    @Test func fallsBackToPunctuationTrimmedWord() {
        #expect(DictionaryLookup.lookup("“serendipity?!”", using: dictionary) == .found(word: "serendipity", definition: "serendipity | noun | luck"))
        #expect(DictionaryLookup.lookup("(serendipity),", using: dictionary).definition != nil)
    }

    @Test func prefersTheTermAsTyped() {
        #expect(DictionaryLookup.lookup("e.g.", using: dictionary) == .found(word: "e.g.", definition: "e.g. | abbreviation | for example"))
    }

    @Test func reportsNotFound() {
        #expect(DictionaryLookup.lookup("zzzzqx", using: dictionary) == .notFound(typed: "zzzzqx"))
        #expect(DictionaryLookup.lookup("!!!", using: dictionary) == .notFound(typed: "!!!"))
    }

    @Test func blankDefinitionCountsAsMissing() {
        #expect(DictionaryLookup.lookup("blank", using: dictionary) == .notFound(typed: "blank"))
    }

    @Test func capsHugeDefinitions() {
        let huge = MockDictionary(entries: ["big": String(repeating: "a", count: DictionaryLookup.maxDefinitionLength + 500)])
        #expect(DictionaryLookup.lookup("big", using: huge).definition?.count == DictionaryLookup.maxDefinitionLength)
    }

    @Test func trimPunctuationKeepsInnerCharacters() {
        #expect(DictionaryLookup.trimPunctuation("-well-known.") == "well-known")
        #expect(DictionaryLookup.trimPunctuation("don’t!") == "don’t")
        #expect(DictionaryLookup.trimPunctuation("$100") == "100")
    }
}

@Suite struct DictionaryQueryTests {
    @Test func recognizesDefinePhrasing() {
        #expect(DictionaryQuery.word(in: "define serendipity") == "serendipity")
        #expect(DictionaryQuery.word(in: "  Define   ice cream ") == "ice cream")
        #expect(DictionaryQuery.word(in: "definition of serendipity") == "serendipity")
        #expect(DictionaryQuery.word(in: "MEANING OF luck") == "luck")
    }

    @Test func needsAWordAndSeparator() {
        #expect(DictionaryQuery.word(in: "define") == nil)
        #expect(DictionaryQuery.word(in: "define ") == nil)
        #expect(DictionaryQuery.word(in: "defined") == nil)
        #expect(DictionaryQuery.word(in: "definitions today") == nil)
        #expect(DictionaryQuery.word(in: "redefine x") == nil)
        #expect(DictionaryQuery.word(in: "") == nil)
    }

    @Test func summaryIsOneShortLine() {
        #expect(DictionaryQuery.summary(of: "first   line\nsecond") == "first line")
        #expect(DictionaryQuery.summary(of: String(repeating: "x", count: 300), limit: 10) == String(repeating: "x", count: 10) + "…")
    }
}
