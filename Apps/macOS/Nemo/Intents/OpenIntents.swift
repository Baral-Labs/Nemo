import AppIntents
import NemoCore

/// The launcher scopes Search Nemo can open (see `SearchScope.intentScopes`).
enum NemoSearchScope: String, AppEnum {
    case files, contacts, calendar, reminders, browser, clipboard, transform, emoji, processes, ai, web

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Search Scope"

    static let caseDisplayRepresentations: [NemoSearchScope: DisplayRepresentation] = [
        .files: "Files",
        .contacts: "Contacts",
        .calendar: "Calendar",
        .reminders: "Reminders",
        .browser: "Browser",
        .clipboard: "Clipboard History",
        .transform: "Transform Clipboard",
        .emoji: "Emoji",
        .processes: "Processes & Ports",
        .ai: "Ask AI",
        .web: "Web",
    ]

    /// The scope's ID, as `nemo://search?scope=` takes it.
    var scopeID: String {
        switch self {
        case .files: SearchScope.files.id
        case .contacts: SearchScope.contacts.id
        case .calendar: SearchScope.calendar.id
        case .reminders: SearchScope.reminders.id
        case .browser: SearchScope.browser.id
        case .clipboard: SearchScope.clipboard.id
        case .transform: SearchScope.transform.id
        case .emoji: SearchScope.emoji.id
        case .processes: SearchScope.processes.id
        case .ai: SearchScope.ai.id
        case .web: SearchScope.web.id
        }
    }
}

/// "Search Nemo": opens the launcher, optionally in a scope and with a query typed in.
struct SearchNemoIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Nemo"
    static let description = IntentDescription(
        "Opens the Nemo launcher, optionally in a search scope such as Files or Web and with a query already typed.",
        categoryName: "Launcher",
        searchKeywords: ["launcher", "find", "files", "apps"]
    )
    static let openAppWhenRun = true

    @Parameter(title: "Scope")
    var scope: NemoSearchScope?

    @Parameter(title: "Query")
    var query: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Search Nemo for \(\.$query) in \(\.$scope)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try IntentAI.open(.search(query: query ?? "", scope: scope?.scopeID))
        return .result()
    }
}

/// "Open Nemo Chat": opens the Chat window; a starting prompt waits in the composer, unsent.
struct OpenNemoChatIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Nemo Chat"
    static let description = IntentDescription(
        "Opens the Nemo Chat window, optionally with a starting prompt ready to send.",
        categoryName: "AI",
        searchKeywords: ["AI", "chat", "assistant"]
    )
    static let openAppWhenRun = true

    @Parameter(title: "Starting Prompt")
    var prompt: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Open Nemo Chat with \(\.$prompt)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let text = prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        try IntentAI.open(.chat(prompt: text?.isEmpty == false ? text : nil))
        return .result()
    }
}
