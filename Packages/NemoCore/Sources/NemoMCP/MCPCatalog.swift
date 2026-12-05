import Foundation

/// A connector Nemo knows how to set up, with the facts taken from the vendor's own documentation.
public struct MCPCatalogEntry: Sendable, Identifiable, Equatable {
    public enum Transport: Sendable, Equatable {
        case http(url: String)
        case stdio(command: String, arguments: [String])
    }

    public enum Auth: Sendable, Equatable {
        /// Browser sign-in (OAuth). `needsOwnApp` is for servers without dynamic client registration:
        /// the user supplies the client ID (and secret) of an app they registered with the vendor.
        case oauth(needsOwnApp: Bool)
        /// A personal access token sent in a request header, kept in the Keychain.
        case tokenHeader(name: String, prefix: String, label: String)
        /// A secret passed to a local program as an environment variable, kept in the Keychain.
        case tokenEnvironment(name: String, label: String)
        /// Nothing for Nemo to manage: the server signs in by itself, or needs no credentials.
        case none
    }

    public let id: String
    public let name: String
    public let summary: String
    public let transport: Transport
    public let auth: Auth
    public let scopes: String?
    /// A fixed loopback port for the OAuth redirect, for vendors that need the URL registered in advance.
    public let redirectPort: Int?
    public let setup: String
    public let docsURL: URL

    public var needsOwnOAuthApp: Bool {
        if case .oauth(let needsOwnApp) = auth { return needsOwnApp }
        return false
    }

    /// The secret the user has to provide before the connector can work, if any.
    public var tokenPrompt: String? {
        switch auth {
        case .tokenHeader(_, _, let label), .tokenEnvironment(_, let label): label
        default: nil
        }
    }

    /// A ready-to-save server for this entry. The caller stores any secret separately.
    public func makeServer(oauthClientID: String? = nil) -> MCPServerConfig {
        let clientID = oauthClientID?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch transport {
        case .http(let url):
            return MCPServerConfig(
                name: name, kind: .http, url: url,
                oauthClientID: clientID?.isEmpty == false ? clientID : nil,
                oauthScopes: scopes, oauthRedirectPort: redirectPort, catalogID: id)
        case .stdio(let command, let arguments):
            return MCPServerConfig(name: name, kind: .stdio, command: command, arguments: arguments, catalogID: id)
        }
    }

    /// The secret's key and the value to store for a token the user typed in.
    public func secret(forToken token: String) -> (key: String, value: String)? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch auth {
        case .tokenHeader(let name, let prefix, _): return (name, prefix + trimmed)
        case .tokenEnvironment(let name, _): return (name, trimmed)
        default: return nil
        }
    }
}

public enum MCPCatalog {
    public static let all: [MCPCatalogEntry] = [granola, microsoft365, notion, linear, github, slack]

    public static func entry(id: String) -> MCPCatalogEntry? { all.first { $0.id == id } }

    public static let granola = MCPCatalogEntry(
        id: "granola",
        name: "Granola",
        summary: "Search and read your meeting notes and transcripts.",
        transport: .http(url: "https://mcp.granola.ai/mcp"),
        auth: .oauth(needsOwnApp: false),
        scopes: nil, redirectPort: nil,
        setup: "Sign in with your Granola account in the browser window that opens. Access depends on your Granola plan, and workspace admins can restrict what the connector may read.",
        docsURL: URL(string: "https://docs.granola.ai/help-center/sharing/integrations/mcp")!)

    public static let microsoft365 = MCPCatalogEntry(
        id: "microsoft-365",
        name: "Microsoft 365",
        summary: "Outlook mail and calendar, Teams chats, files and people, through Microsoft's WorkIQ.",
        transport: .stdio(command: "npx", arguments: ["-y", "@microsoft/workiq@latest", "mcp"]),
        auth: .none,
        scopes: nil, redirectPort: nil,
        setup: "Runs Microsoft's WorkIQ server locally, which needs Node.js 18 or later. It signs in to your Microsoft account by itself on first use, and your organisation's admin must have granted consent for WorkIQ. WorkIQ is a preview, and Nemo has not verified a hosted WorkIQ endpoint, so this entry uses the local program.",
        docsURL: URL(string: "https://github.com/microsoft/work-iq")!)

    public static let notion = MCPCatalogEntry(
        id: "notion",
        name: "Notion",
        summary: "Search, read and edit pages and databases in your workspace.",
        transport: .http(url: "https://mcp.notion.com/mcp"),
        auth: .oauth(needsOwnApp: false),
        scopes: nil, redirectPort: nil,
        setup: "Sign in with Notion in the browser window that opens and choose the workspace to share. The connector acts with your own permissions.",
        docsURL: URL(string: "https://developers.notion.com/guides/mcp/get-started-with-mcp")!)

    public static let linear = MCPCatalogEntry(
        id: "linear",
        name: "Linear",
        summary: "Find, create and update issues, projects and comments.",
        transport: .http(url: "https://mcp.linear.app/mcp"),
        auth: .oauth(needsOwnApp: false),
        scopes: nil, redirectPort: nil,
        setup: "Sign in with Linear in the browser window that opens. For a read-only connection, change the address to https://mcp.linear.app/mcp/readonly after adding it.",
        docsURL: URL(string: "https://linear.app/docs/mcp")!)

    public static let github = MCPCatalogEntry(
        id: "github",
        name: "GitHub",
        summary: "Work with repositories, issues, pull requests and Actions.",
        transport: .http(url: "https://api.githubcopilot.com/mcp/"),
        auth: .tokenHeader(name: "Authorization", prefix: "Bearer ", label: "GitHub personal access token"),
        scopes: nil, redirectPort: nil,
        setup: "Create a personal access token at github.com/settings/tokens, granting only the permissions you want the agent to have, and paste it here. It is kept in your Keychain. For read-only access, change the address to https://api.githubcopilot.com/mcp/readonly after adding it.",
        docsURL: URL(string: "https://github.com/github/github-mcp-server/blob/main/docs/remote-server.md")!)

    /// Loopback port Nemo asks Slack to redirect to, so the redirect URL can be registered ahead of time.
    public static let slackRedirectPort = 53682

    public static let slack = MCPCatalogEntry(
        id: "slack",
        name: "Slack",
        summary: "Search messages and channels, read threads and canvases.",
        transport: .http(url: "https://mcp.slack.com/mcp"),
        auth: .oauth(needsOwnApp: true),
        scopes: "search:read.public search:read.private channels:history channels:read users:read canvases:read",
        redirectPort: slackRedirectPort,
        setup: "Slack doesn't allow open registration, so you need your own Slack app that is internal to your workspace or published in the Slack Marketplace. Add the user scopes listed in the Scopes field and the redirect URL http://127.0.0.1:\(slackRedirectPort)/callback, then paste the app's client ID here and its client secret in the Connector section. To let the agent post messages, also add the chat:write scope. Nemo has not been able to confirm that Slack accepts a loopback redirect URL, so if sign-in is refused, check Slack's documentation.",
        docsURL: URL(string: "https://docs.slack.dev/ai/slack-mcp-server")!)
}
