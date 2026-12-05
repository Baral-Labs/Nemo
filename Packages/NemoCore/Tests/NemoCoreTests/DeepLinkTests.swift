import Foundation
import Testing
@testable import NemoCore

@Suite struct DeepLinkTests {
    @Test func parsesOpen() {
        #expect(DeepLink(url: URL(string: "nemo://open")!) == .open)
    }

    @Test func parsesSearchQuery() {
        #expect(DeepLink(url: URL(string: "nemo://search?q=hello%20world")!) == .search(query: "hello world"))
    }

    @Test func searchWithoutQueryIsEmpty() {
        #expect(DeepLink(url: URL(string: "nemo://search")!) == .search(query: ""))
    }

    @Test func parsesSettingsCaseInsensitively() {
        #expect(DeepLink(url: URL(string: "Nemo://Settings")!) == .settings())
        #expect(DeepLink(url: URL(string: "nemo://settings/Clipboard")!) == .settings(pane: "clipboard"))
    }

    @Test func parsesChat() {
        #expect(DeepLink(url: URL(string: "nemo://chat")!) == .chat())
        #expect(DeepLink(url: URL(string: "nemo://chat/ABC-123")!) == .chat(id: "ABC-123"))
    }

    @Test func parsesChatPrompt() {
        #expect(DeepLink(url: URL(string: "nemo://chat?prompt=Plan%20my%20day")!) == .chat(prompt: "Plan my day"))
        #expect(DeepLink(url: URL(string: "nemo://chat?prompt=")!) == .chat())
    }

    @Test func builtURLsRoundTrip() {
        let links: [DeepLink] = [
            .open,
            .search(query: ""),
            .search(query: "annual report & more", scope: "files"),
            .search(query: "50% off + tax=2", scope: nil),
            .settings(),
            .settings(pane: "ai"),
            .chat(),
            .chat(id: "ABC-123"),
            .chat(prompt: "What's 15% of 80? Café ☕ #1"),
            .aiCommand(id: "builtin.summarize"),
        ]
        for link in links {
            #expect(DeepLink(url: link.url) == link, "\(link) -> \(link.url)")
        }
    }

    @Test func builtURLsUseTheCurrentScheme() {
        #expect(DeepLink.search(query: "x", scope: "files").url.absoluteString == "nemo://search?scope=files&q=x")
        #expect(DeepLink.chat().url.absoluteString == "nemo://chat")
    }

    @Test func parsesAICommand() {
        #expect(DeepLink(url: URL(string: "nemo://ai-command/builtin.summarize")!) == .aiCommand(id: "builtin.summarize"))
        #expect(DeepLink(url: URL(string: "nemo://ai-command")!) == nil)
    }

    @Test func acceptsLegacySchemeLinks() {
        #expect(DeepLink(url: URL(string: "superspot://open")!) == .open)
        #expect(DeepLink(url: URL(string: "SuperSpot://settings/ai")!) == .settings(pane: "ai"))
    }

    @Test func rejectsOtherSchemesAndUnknownHosts() {
        #expect(DeepLink(url: URL(string: "otherapp://open")!) == nil)
        #expect(DeepLink(url: URL(string: "nemo://unknown")!) == nil)
    }

    @Test func linksNeverStageShellCommands() {
        let keywords = ["shell": "sh", "files": "f"]
        func safe(_ query: String, _ scope: String? = nil) -> (String, String?) {
            let result = DeepLink.safeSearch(query: query, scope: scope, scopeKeywords: keywords)
            return (result.query, result.scope)
        }
        #expect(safe("rm -rf ~", "shell") == ("", "shell"))
        #expect(safe(">rm -rf ~") == ("", "shell"))
        #expect(safe("  > rm -rf ~") == ("", "shell"))
        #expect(safe("SH rm -rf ~") == ("", "shell"))
        #expect(safe(">rm -rf ~", "nope") == ("", "shell"))
        // Other scopes and plain searches keep their query.
        #expect(safe(">notes", "files") == (">notes", "files"))
        #expect(safe("f budget") == ("f budget", nil))
        #expect(safe("shell scripts") == ("shell scripts", nil))
    }
}
