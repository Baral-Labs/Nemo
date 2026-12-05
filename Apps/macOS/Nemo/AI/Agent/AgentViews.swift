import NemoAgent
import NemoAI
import SwiftUI

enum ToolStepStatus {
    case awaitingApproval, running, done, failed, stopped
}

extension AIConversation {
    func toolResult(for callID: String) -> ChatMessage? {
        messages.last { $0.role == .tool && $0.toolCallID == callID }
    }

    func status(of call: AIToolCall) -> ToolStepStatus {
        if pendingApproval?.id == call.id { return .awaitingApproval }
        if runningToolCallID == call.id { return .running }
        if let result = toolResult(for: call.id) {
            return failedToolCallIDs.contains(call.id) || AgentResultText.isFailure(result.content) ? .failed : .done
        }
        return isStreaming ? .running : .stopped
    }

    /// Whether a tool step already shows activity, so a separate spinner would be redundant.
    var isToolBusy: Bool { pendingApproval != nil || runningToolCallID != nil }
}

enum AgentResultText {
    static func isFailure(_ content: String) -> Bool {
        content.hasPrefix("Error: ") || content.hasPrefix("The user declined")
    }
}

/// One tool call in a transcript: what it does, its status, and (expandable) what it returned.
struct ToolStepRow: View {
    let call: AIToolCall
    let status: ToolStepStatus
    let result: String?
    var compact = false
    @State private var expanded = false

    private var tool: (any AgentTool)? { AgentServices.registry[call.name] }
    private var title: String { tool?.title ?? call.name }
    private var summary: String {
        tool?.summary(for: JSONValue.parse(call.arguments) ?? [:]) ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if result != nil { expanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    statusIcon.frame(width: 14)
                    Text(title).fontWeight(.medium)
                    if !summary.isEmpty, summary != title {
                        Text(summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if result != nil {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded, let result {
                ScrollView {
                    Text(result)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .font(.system(size: compact ? 12 : 12.5))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch status {
        case .awaitingApproval:
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .running:
            ProgressView().controlSize(.mini)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .stopped:
            Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }
}

/// The tool calls an assistant message made, each with its live status.
struct ToolSteps: View {
    let message: ChatMessage
    let conversation: AIConversation
    var compact = false

    var body: some View {
        if !message.toolCalls.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(message.toolCalls) { call in
                    let status = conversation.status(of: call)
                    let result = conversation.toolResult(for: call.id)?.content
                    if status == .done, let result, let change = MemoryChange(call: call, result: result) {
                        MemoryChip(change: change, compact: compact)
                    } else {
                        ToolStepRow(call: call, status: status, result: result, compact: compact)
                    }
                }
            }
        }
    }
}

/// A finished change to the saved memory, read back from its tool result.
struct MemoryChange: Equatable {
    enum Kind { case saved, forgot, updated }
    let kind: Kind
    /// The memory saved or forgotten, or the new version of an updated one.
    let text: String
    /// The version an update replaced.
    var previous: String?

    init?(call: AIToolCall, result: String) {
        switch call.name {
        // "remember" both saves and replaces, so which it did is read from the result.
        case RememberTool.toolName:
            if let text = Self.value(after: "Saved: ", in: result) {
                (kind, self.text) = (.saved, text)
            } else if let pair = Self.value(after: "Updated: ", in: result), let arrow = pair.range(of: " → ") {
                (kind, previous, text) = (.updated, String(pair[..<arrow.lowerBound]), String(pair[arrow.upperBound...]))
            } else {
                return nil
            }
        case ForgetTool.toolName:
            guard let text = Self.value(after: "Forgot: ", in: result) else { return nil }
            (kind, self.text) = (.forgot, text)
        default:
            return nil
        }
    }

    private static func value(after prefix: String, in result: String) -> String? {
        guard result.hasPrefix(prefix) else { return nil }
        let value = String(result.dropFirst(prefix.count))
        return value.isEmpty ? nil : value
    }
}

/// Shows a change to the saved memory in the transcript, with Undo and a way to manage memory.
struct MemoryChip: View {
    let change: MemoryChange
    var compact = false
    @State private var undone = false
    @State private var undoError: String?

    private var label: String {
        if undone { return "Undone" }
        switch change.kind {
        case .saved: return "Saved to memory"
        case .forgot: return "Forgot"
        case .updated: return "Updated memory"
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: change.kind == .forgot ? "brain" : "brain.head.profile")
                .foregroundStyle(undone ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(width: 14)
            Text(label).fontWeight(.medium)
            Text(undoError ?? change.text)
                .foregroundStyle(undoError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                .strikethrough(undone && change.kind != .forgot)
                .lineLimit(1).truncationMode(.tail)
                .help(change.previous.map { "Was: \($0)" } ?? change.text)
            Spacer(minLength: 0)
            if !undone {
                Button("Undo", action: undo)
            }
            Button("Manage…") {
                (NSApp.delegate as? AppDelegate)?.showSettings(pane: SettingsPane.ai.rawValue)
            }
        }
        .buttonStyle(.link)
        .font(.system(size: compact ? 12 : 12.5))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func undo() {
        let store = AgentServices.memory
        do {
            switch change.kind {
            case .saved:
                guard let item = store.all().first(where: { $0.text == change.text }) else { throw MemoryError.notFound }
                store.delete(id: item.id)
            case .forgot:
                try store.add(change.text, source: .user)
            case .updated:
                guard let previous = change.previous,
                      let item = store.all().first(where: { $0.text == change.text }) else { throw MemoryError.notFound }
                try store.update(id: item.id, text: previous)
            }
            undone = true
        } catch {
            undoError = error.localizedDescription
        }
    }
}

/// Asks the user whether the assistant may run a tool.
struct ToolApprovalCard: View {
    let request: ToolApprovalRequest
    var showsShortcuts = false
    let decide: (ApprovalDecision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: request.risk == .destructive ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                    .foregroundStyle(request.risk == .destructive ? .red : .orange)
                Text("Allow \(request.toolTitle)?").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(request.risk == .destructive ? "Can’t be undone" : "Makes changes")
                    .font(.system(size: 10.5, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((request.risk == .destructive ? Color.red : Color.orange).opacity(0.15), in: Capsule())
                    .foregroundStyle(request.risk == .destructive ? .red : .orange)
            }
            Text(request.summary)
                .font(.system(size: 12, design: request.call.name == "run_shell_command" ? .monospaced : .default))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                Button(showsShortcuts ? "Deny  ⌃D" : "Deny") { decide(.deny) }
                if request.canAlwaysAllow {
                    Button("Always Allow") { decide(.allowAlways) }
                }
                Button(showsShortcuts ? "Allow  ⌘↵" : "Allow") { decide(.allowOnce) }
                    .keyboardShortcut(showsShortcuts ? nil : .defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.orange.opacity(0.25)))
    }
}
