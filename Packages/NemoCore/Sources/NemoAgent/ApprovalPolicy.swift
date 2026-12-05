import Foundation
import NemoCore
import OSLog

/// Which write tools run without asking. Destructive tools always ask; read tools never do.
public final class ApprovalPolicy: @unchecked Sendable {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Agent")
    private let url: URL?
    private let lock = NSLock()
    private var allowed: Set<String>

    /// `url` stores the "Always Allow" choices; `nil` keeps them in memory only.
    public init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let names = try? JSONDecoder().decode([String].self, from: data) {
            allowed = Set(names)
        } else {
            allowed = []
        }
    }

    public var alwaysAllowed: [String] { lock.withLock { allowed.sorted() } }

    /// Whether the user must approve this call. `tainted` means untrusted content is already in the
    /// conversation, so always-allowed write tools ask again (prompt-injection guard).
    public func requiresApproval(_ tool: any AgentTool, tainted: Bool) -> Bool {
        switch tool.risk {
        case .read: false
        case .destructive: true
        case .write: tainted || !lock.withLock { allowed.contains(tool.name) }
        }
    }

    /// Remembers "Always Allow" for a write tool. Destructive tools are never remembered.
    public func allowAlways(_ tool: any AgentTool) {
        guard tool.risk == .write else { return }
        update { $0.insert(tool.name) }
    }

    public func revoke(_ name: String) { update { $0.remove(name) } }
    public func revokeAll() { update { $0.removeAll() } }

    private func update(_ change: (inout Set<String>) -> Void) {
        let names: [String] = lock.withLock {
            change(&allowed)
            return allowed.sorted()
        }
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(names).write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Couldn't save tool approvals: \(error.localizedDescription, privacy: .public)")
        }
    }
}
