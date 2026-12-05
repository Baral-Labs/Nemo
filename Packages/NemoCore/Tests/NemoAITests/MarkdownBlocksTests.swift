import Testing
@testable import NemoAI

@Suite struct MarkdownBlocksTests {
    @Test func headingsParagraphsAndRules() {
        let blocks = MarkdownParser.blocks(from: "# Title\nfirst line\nsecond line\n\n---\n## Sub ##")
        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph("first line\nsecond line"),
            .rule,
            .heading(level: 2, text: "Sub"),
        ])
    }

    @Test func hashWithoutSpaceIsText() {
        #expect(MarkdownParser.blocks(from: "#hashtag") == [.paragraph("#hashtag")])
    }

    @Test func fencedCode() {
        let blocks = MarkdownParser.blocks(from: "Run:\n```swift\nlet a = 1\n\nprint(a)\n```\nDone")
        #expect(blocks == [
            .paragraph("Run:"),
            .code(language: "swift", text: "let a = 1\n\nprint(a)", isClosed: true),
            .paragraph("Done"),
        ])
    }

    @Test func unclosedFenceWhileStreaming() {
        #expect(MarkdownParser.blocks(from: "```\nls -la") == [.code(language: nil, text: "ls -la", isClosed: false)])
    }

    @Test func lists() {
        let blocks = MarkdownParser.blocks(from: "- one\n  - nested\n2. two\n- [x] done\n- [ ] todo\n  continued")
        #expect(blocks == [
            .listItem(marker: nil, depth: 0, text: "one", checked: nil),
            .listItem(marker: nil, depth: 1, text: "nested", checked: nil),
            .listItem(marker: 2, depth: 0, text: "two", checked: nil),
            .listItem(marker: nil, depth: 0, text: "done", checked: true),
            .listItem(marker: nil, depth: 0, text: "todo\ncontinued", checked: false),
        ])
    }

    @Test func emphasisIsNotAList() {
        #expect(MarkdownParser.blocks(from: "*bold* text") == [.paragraph("*bold* text")])
    }

    @Test func quotes() {
        #expect(MarkdownParser.blocks(from: "> a\n> b\n\nc") == [.quote("a\nb"), .paragraph("c")])
    }

    @Test func tables() {
        let blocks = MarkdownParser.blocks(from: "| A | B |\n|---|:-:|\n| 1 | 2 |\n| 3 | 4 |\nafter")
        #expect(blocks == [.table(header: ["A", "B"], rows: [["1", "2"], ["3", "4"]]), .paragraph("after")])
    }
}
