import Foundation
import NemoAI
import NemoAgent
import NemoCore

struct SetTimerTool: AgentTool {
    let name = "set_timer"
    let title = "Set Timer"
    let description = "Starts a countdown timer that notifies the user when it ends and shows in the menu bar. The duration is written like 25m, 1h30m, 90s, 1:30 (1 minute 30 seconds), or 'in 10 minutes'."
    let risk = ToolRisk.write
    var parameters: JSONValue {
        toolSchema([
            "duration": stringProperty("How long, such as 25m, 1h30m or 90s."),
            "label": stringProperty("What the timer is for, such as tea."),
        ], required: ["duration"])
    }

    func summary(for arguments: JSONValue) -> String {
        "Set a \(arguments.optionalString("duration") ?? "") timer" + (arguments.optionalString("label").map { ": \($0)" } ?? "")
    }

    func run(_ arguments: JSONValue) async throws -> String {
        let text = try arguments.requiredString("duration")
        guard let parsed = DurationParser.parse(text), parsed.seconds >= 1 else {
            throw ToolError("Couldn't understand the duration “\(text)”. Try 25m, 1h30m or 90s.")
        }
        let label = arguments.optionalString("label") ?? ""
        let timer = await MainActor.run { TimerService.shared.startTimer(seconds: parsed.seconds, label: label) }
        guard let timer else { throw ToolError("The timer couldn't be started; the duration must be between 1 second and 24 hours.") }
        return "Started a \(DurationFormatter.spoken(timer.duration)) timer\(label.isEmpty ? "" : " (\(label))"), ending at \(timer.endDate.formatted(date: .omitted, time: .shortened))."
    }
}

struct ListTimersTool: AgentTool {
    let name = "list_timers"
    let title = "List Timers"
    let description = "Lists the running and paused timers with their time remaining, and whether a Focus session or the stopwatch is running."
    let risk = ToolRisk.read

    func run(_ arguments: JSONValue) async throws -> String {
        await MainActor.run {
            let now = Date.now
            let board = TimerService.shared.board
            var lines = board.timers.filter(\.isActive).map { timer in
                "- \(timer.title): \(DurationFormatter.clock(timer.remaining(at: now))) left\(timer.state == .paused ? " (paused)" : "") [id \(timer.id.uuidString.prefix(8))]"
            }
            if lines.isEmpty { lines = ["No timers are running."] }
            if board.stopwatch.isRunning { lines.append("The stopwatch is running (\(DurationFormatter.stopwatch(board.stopwatch.elapsed(at: now)))).") }
            if let session = FocusService.shared.session, session.remaining(at: now) > 0 {
                lines.append("A Focus session is active, \(DurationFormatter.clock(session.remaining(at: now))) left.")
            }
            return lines.joined(separator: "\n")
        }
    }
}

struct CancelTimerTool: AgentTool {
    let name = "cancel_timer"
    let title = "Cancel Timer"
    let description = "Cancels a running or paused timer, matched by its label or the id from list_timers. Use 'all' to cancel every timer."
    let risk = ToolRisk.write
    var parameters: JSONValue {
        toolSchema(["timer": stringProperty("The timer's label or id, or 'all'.")], required: ["timer"])
    }

    func summary(for arguments: JSONValue) -> String { "Cancel timer \(arguments.optionalString("timer") ?? "")" }

    func run(_ arguments: JSONValue) async throws -> String {
        let query = try arguments.requiredString("timer").trimmingCharacters(in: .whitespaces).lowercased()
        return try await MainActor.run {
            let service = TimerService.shared
            let active = service.board.timers.filter(\.isActive)
            if query == "all" {
                active.forEach { service.cancel($0.id) }
                return "Cancelled \(active.count) timer\(active.count == 1 ? "" : "s")."
            }
            let matches = active.filter {
                $0.id.uuidString.lowercased().hasPrefix(query) || $0.label.lowercased() == query || $0.title.lowercased() == query
            }
            let found = matches.isEmpty ? active.filter { $0.title.lowercased().contains(query) } : matches
            guard let timer = found.first else { throw ToolError("No running timer matches “\(query)”. Use list_timers.") }
            guard found.count == 1 else { throw ToolError("More than one timer matches “\(query)”; use the id from list_timers.") }
            service.cancel(timer.id)
            return "Cancelled the \(timer.title) timer."
        }
    }
}

struct SetFocusTool: AgentTool {
    let name = "set_focus"
    let title = "Focus"
    let description = "Starts or ends a Focus session. Starting quits the blocked apps and closes the blocked websites the user chose in Settings until it ends; the duration is written like 25m or 1h, and without one the user's default length is used."
    let risk = ToolRisk.write
    var parameters: JSONValue {
        toolSchema([
            "on": boolProperty("True to start a Focus session, false to end the current one early."),
            "duration": stringProperty("How long, such as 25m or 1h. Only when starting; omit for the user's default length."),
        ], required: ["on"])
    }

    func summary(for arguments: JSONValue) -> String {
        guard arguments["on"]?.bool != false else { return "End the current Focus session" }
        return "Start a \(arguments.optionalString("duration") ?? "default-length") Focus session"
    }

    func run(_ arguments: JSONValue) async throws -> String {
        guard let on = arguments["on"]?.bool else { throw ToolError("Missing required argument “on”.") }
        guard on else {
            return await MainActor.run {
                guard FocusService.shared.isActive else { return "No Focus session is running." }
                FocusService.shared.endSession()
                return "Focus ended."
            }
        }
        let seconds: TimeInterval
        if let text = arguments.optionalString("duration") {
            guard let parsed = DurationParser.parse(text) else { throw ToolError("Couldn't understand the duration “\(text)”. Try 25m or 1h.") }
            seconds = parsed.seconds
        } else {
            seconds = await MainActor.run { TimeInterval(FocusSettings.defaultMinutes * 60) }
        }
        let started = await MainActor.run { FocusService.shared.startSession(seconds: seconds) }
        guard started else { throw ToolError("Focus can last between 1 second and 12 hours.") }
        return "Focus started for \(DurationFormatter.spoken(seconds))."
    }
}
