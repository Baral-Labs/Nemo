import Foundation
import NemoAgent
import NemoAI

/// The approval rules, audit log and tool set shared by every conversation.
enum AgentServices {
    static let policy = ApprovalPolicy(url: AppPaths.agentApprovals)
    static let audit = AuditLog(url: AppPaths.agentAudit)

    static let memory = MemoryStore(url: AppPaths.memory)

    /// The tools that ship with Nemo, including the memory tools.
    static let builtInRegistry = ToolRegistry(builtInTools + memory.tools())

    private static let builtInTools: [any AgentTool] = [
        ListRemindersTool(), CreateReminderTool(), CompleteReminderTool(),
        ListEventsTool(), CreateEventTool(),
        SearchFilesTool(), ReadTextFileTool(),
        ReadClipboardTool(), WriteClipboardTool(),
        ListRunningAppsTool(), OpenTool(), QuitAppTool(),
        SetDarkModeTool(), SetVolumeTool(),
        ListShortcutsTool(), RunShortcutTool(),
        AppleNotesReadTool(), AppleNotesWriteTool(),
        NemoNotesReadTool(), NemoNotesWriteTool(),
        MailReadTool(), MailDraftTool(), SendMailTool(),
        ListBrowserTabsTool(), ReadBrowserTabTool(),
        SearchWebTool(), ReadWebPageTool(),
        SetTimerTool(), ListTimersTool(), CancelTimerTool(), SetFocusTool(),
        RunShellCommandTool(),
    ]

    /// Every tool, Nemo's own plus the connected MCP ones; use for looking tools up by name.
    @MainActor static var registry: ToolRegistry { MCPService.shared.registry }

    /// The tools offered to the model, without the ones this Mac can't use.
    @MainActor static var activeRegistry: ToolRegistry { registry.excluding(inactiveToolNames) }

    /// Tools left out because their feature is switched off or their permission was refused.
    ///
    /// Permissions are only held against a tool once they are denied: while access is still
    /// undecided the tool stays, so that asking for it is what brings up the system prompt.
    @MainActor static var inactiveToolNames: Set<String> {
        var excluded: Set<String> = []
        if !AISettings.shared.configuration.memoryEnabled { excluded.formUnion(MemoryStore.toolNames) }
        if !Preferences.agentWebAccess { excluded.formUnion(["search_web", "read_web_page"]) }
        if !Preferences.notesEnabled { excluded.formUnion(["nemo_notes_read", "nemo_notes_write"]) }
        if Preferences.enabledBrowsers.isEmpty { excluded.formUnion(["list_browser_tabs", "read_browser_tab"]) }
        if AppPermission.reminders.status == .denied {
            excluded.formUnion(["list_reminders", "create_reminder", "complete_reminder"])
        }
        if AppPermission.calendars.status == .denied {
            excluded.formUnion(["list_calendar_events", "create_calendar_event"])
        }
        return excluded
    }

    /// The few tools offered to Apple's on-device model, whose context fits only a handful.
    static let onDeviceToolNames: Set<String> = MemoryStore.toolNames.union([
        "list_calendar_events", "list_reminders", "create_reminder", "set_timer",
    ])

    /// The tools offered to a model from `kind`.
    @MainActor static func activeRegistry(for kind: AIProviderKind) -> ToolRegistry {
        kind.isOnDevice ? activeRegistry.only(onDeviceToolNames) : activeRegistry
    }

    /// `system` with this Mac's settings when shared, and the saved memory when Memory is on.
    @MainActor static func systemPrompt(_ system: String?) -> String? {
        let system = PersonalContext.adding(PersonalizationService.context, to: system)
        return AISettings.shared.configuration.memoryEnabled
            ? AgentPrompt.addingMemory(memory.all(), to: system) : system
    }
}

/// A JSON Schema object with the given properties.
func toolSchema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
    var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
    if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
    return .object(schema)
}

func stringProperty(_ description: String, values: [String]? = nil) -> JSONValue {
    var property: [String: JSONValue] = ["type": "string", "description": .string(description)]
    if let values { property["enum"] = .array(values.map { .string($0) }) }
    return .object(property)
}

func numberProperty(_ description: String) -> JSONValue {
    ["type": "integer", "description": .string(description)]
}

func boolProperty(_ description: String) -> JSONValue {
    ["type": "boolean", "description": .string(description)]
}

extension JSONValue {
    /// An optional integer argument clamped to `range`.
    func clampedInt(_ key: String, default value: Int, in range: ClosedRange<Int>) -> Int {
        min(max(self[key]?.int ?? value, range.lowerBound), range.upperBound)
    }
}
