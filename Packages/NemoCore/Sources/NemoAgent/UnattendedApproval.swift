import Foundation

/// The approval rules for a run nobody is watching, such as a scheduled task. There is nobody to ask,
/// so a tool either was pre-approved when the task was set up or it is refused.
public struct UnattendedApproval: Sendable, Equatable {
    /// Names of the write tools the user pre-approved for this run. Read tools always run.
    public var allowedTools: Set<String>

    public init(allowedTools: Set<String>) {
        self.allowedTools = allowedTools
    }

    /// Why `tool` may not run now, or `nil` when it may.
    public func denialReason(for tool: any AgentTool, tainted: Bool) -> String? {
        switch tool.risk {
        case .read:
            return nil
        case .destructive:
            return "“\(tool.title)” can lose data or run code, so it never runs unattended."
        case .write:
            guard allowedTools.contains(tool.name) else {
                return "“\(tool.title)” isn't pre-approved for this scheduled task."
            }
            if tainted {
                return "“\(tool.title)” was blocked because the task already read content written by someone else."
            }
            return nil
        }
    }
}
