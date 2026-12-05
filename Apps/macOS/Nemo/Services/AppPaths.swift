import Foundation
import NemoCore

enum AppPaths {
    /// `~/Library/Application Support/Nemo`, created on first access and readable only by its owner
    /// (it holds clipboard and chat history).
    static let supportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appending(path: AppIdentity.name, directoryHint: .isDirectory)
        let ownerOnly: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: ownerOnly)
        try? FileManager.default.setAttributes(ownerOnly, ofItemAtPath: url.path(percentEncoded: false))
        return url
    }()

    static var ranking: URL { supportDirectory.appending(path: "ranking.json") }
    static var aliases: URL { supportDirectory.appending(path: "aliases.json") }

    static var notesDirectory: URL { supportDirectory.appending(path: "Notes", directoryHint: .isDirectory) }
    static var screenshotIndexDirectory: URL { supportDirectory.appending(path: "Screenshots", directoryHint: .isDirectory) }

    /// `AI/`, holding the AI configuration and chat history (keys live in the Keychain).
    static let aiDirectory: URL = {
        let url = supportDirectory.appending(path: "AI", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    static var aiConfiguration: URL { aiDirectory.appending(path: "config.json") }
    static var aiChats: URL { aiDirectory.appending(path: "chats.sqlite") }
    static var agentApprovals: URL { aiDirectory.appending(path: "agent-approvals.json") }
    static var agentAudit: URL { aiDirectory.appending(path: "agent-audit.jsonl") }
    static var memory: URL { aiDirectory.appending(path: "memory.json") }
    static var scheduledTasks: URL { aiDirectory.appending(path: "scheduled-tasks.json") }
    static var taskRuns: URL { aiDirectory.appending(path: "task-runs.json") }
    static var mcpServers: URL { aiDirectory.appending(path: "mcp-servers.json") }
}
