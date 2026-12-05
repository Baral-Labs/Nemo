import Foundation
import NemoAI
import NemoAgent
import NemoCore

struct SearchWebTool: AgentTool {
    let name = "search_web"
    let title = "Search Web"
    let description = "Searches the web using the user's configured search API. Returns source URLs, titles and snippets, not full pages. Use read_web_page for more evidence and cite source URLs in your answer."
    let risk = ToolRisk.read
    let untrustedOutput = true
    var parameters: JSONValue {
        toolSchema(["query": stringProperty("The web search query (maximum 2,000 characters).")], required: ["query"])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let query = try arguments.requiredString("query")
        let results = try await search(query)
        if results.isEmpty { return "No web results found." }
        return results.enumerated().map { index, result in
            "[\(index + 1)] \(String(result.title.prefix(500)))\nSource: \(result.url)\nSearch snippet: \(String(result.snippet.prefix(2_000)))"
        }.joined(separator: "\n\n")
    }

    @MainActor
    private func search(_ query: String) async throws -> [WebResult] {
        guard Preferences.agentWebAccess else {
            throw ToolError("AI web access is off. Enable it in Settings › Browser & Web.")
        }
        guard let provider = Preferences.webResultsProvider else {
            throw ToolError("Select a Web Results provider in Settings › Browser & Web to search the web.")
        }
        return try await WebSearchService.shared.searchResults(provider, query: query)
    }
}

struct ReadWebPageTool: AgentTool {
    let name = "read_web_page"
    let title = "Read Web Page"
    let description = "Reads bounded text from a public HTTPS URL without opening a browser or using sign-ins. Does not execute JavaScript; private-network URLs and unsupported content are refused. Cite the returned source URL."
    let risk = ToolRisk.read
    let untrustedOutput = true
    var parameters: JSONValue {
        toolSchema(["url": stringProperty("A public HTTPS source URL.")], required: ["url"])
    }

    func run(_ arguments: JSONValue) async throws -> String {
        guard await isEnabled else {
            throw ToolError("AI web access is off. Enable it in Settings › Browser & Web.")
        }
        let string = try arguments.requiredString("url")
        guard string.count <= 8_192, let url = URL(string: string) else {
            throw ToolError("Enter a valid public HTTPS URL.")
        }
        let page = try await WebPageReader().read(url: url)
        let suffix = page.truncated ? "\n\n(The page was truncated.)" : ""
        return "Source: \(page.url.absoluteString)\n\n\(page.text.isEmpty ? "(The page has no readable text.)" : page.text)\(suffix)"
    }

    @MainActor private var isEnabled: Bool { Preferences.agentWebAccess }
}
