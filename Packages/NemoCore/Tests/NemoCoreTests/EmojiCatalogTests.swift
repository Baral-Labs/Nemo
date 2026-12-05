import Testing
@testable import NemoCore

struct EmojiCatalogTests {
    let catalog = EmojiCatalog(names: [
        "😀": "grinning face",
        "😂": "face with tears of joy",
        "❤️": "red heart",
        "🔥": "fire",
        "🧯": "fire extinguisher",
        "🇫🇷": "flag of France",
    ])

    @Test func ranksExactThenPrefixThenWord() {
        let results = catalog.search("fire").map(\.character)
        #expect(results.prefix(2) == ["🔥", "🧯"])
    }

    @Test func matchesWordPrefixesInAnyOrder() {
        #expect(catalog.search("tears face").map(\.character) == ["😂"])
        #expect(catalog.search("fra").map(\.character) == ["🇫🇷"])
    }

    @Test func aliasesFindChatShorthand() {
        let results = catalog.search("lol").map(\.character)
        #expect(results.contains("😂"))
        #expect(catalog.search("love").map(\.character).contains("❤️"))
    }

    @Test func fallsBackToUnicodeNames() {
        let fallback = EmojiCatalog(names: nil)
        #expect(fallback.emoji.count > 500)
        #expect(fallback.search("grinning").map(\.character).contains("😀"))
    }

    @Test func emptyQueryReturnsCatalogOrder() {
        #expect(catalog.search("").map(\.character) == ["😀", "😂", "❤️", "🔥", "🧯", "🇫🇷"])
    }

    @Test func bundledDataHasUnicodeGroupsInOrder() {
        let bundled = EmojiCatalog(names: nil)
        let groups = bundled.groups.map(\.name)
        #expect(groups.first == "Smileys & People")
        #expect(groups.last == "Flags")
        #expect(Set(groups).count == groups.count)
        #expect(bundled.emoji.first?.character == "😀")
        #expect(!bundled.emoji.contains { $0.character.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) } })
    }

    @Test func systemNamesOverrideAndFilterAcrossVariationSelectors() {
        let bundled = EmojiCatalog.parse("""
        # comment
        @Smileys & People
        😀\tgrinning face
        @Symbols
        ❤️\tred heart
        🆕\tnew button
        """)
        let catalog = EmojiCatalog(names: ["😀": "Grinning Face", "❤": "heart"], bundled: bundled)
        #expect(catalog.emoji == [
            Emoji(character: "😀", name: "grinning face", group: "Smileys & People"),
            Emoji(character: "❤", name: "heart", group: "Symbols"),
        ])
        #expect(catalog.groups.map(\.name) == ["Smileys & People", "Symbols"])
    }
}
