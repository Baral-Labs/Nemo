import NemoAgent
import NemoAI
import NemoCore
import SwiftUI

/// Settings › Scheduled Tasks: prompts the agent runs on a schedule, with no one there to approve anything.
struct ScheduledTasksSettingsView: View {
    @State private var service = ScheduledTasksService.shared
    @State private var settings = AISettings.shared
    @State private var selection: UUID?
    @State private var launchAtLogin = LaunchAtLogin.isEnabled

    var body: some View {
        SettingsForm(pane: .tasks) {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Tasks")
                        Spacer()
                        Button("New Task", action: add).controlSize(.small)
                        Button("Run Now") { if let id = selection { service.runNow(id) } }
                            .controlSize(.small)
                            .disabled(selection == nil || selection.map(service.runningIDs.contains) == true)
                        Button("Delete", action: deleteSelected)
                            .controlSize(.small)
                            .disabled(selection == nil)
                    }
                    List(service.tasks, selection: $selection) { task in
                        TaskRow(task: task, isRunning: service.runningIDs.contains(task.id)) { enabled in
                            var updated = task
                            updated.isEnabled = enabled
                            service.save(updated)
                        }
                    }
                    .frame(height: 160)
                    .overlay {
                        if service.tasks.isEmpty {
                            Text("No scheduled tasks yet").foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Scheduled Tasks")
            } footer: {
                SettingsFooter("Nemo checks the clock while it's running, so keep it open or turn on Launch at Login. Runs missed while Nemo was closed or the Mac slept still happen if they're less than a day old.")
            }
            if let id = selection, service.task(id: id) != nil {
                TaskEditor(task: Binding(get: { service.task(id: id) ?? ScheduledTask(name: "", prompt: "", schedule: "") },
                                         set: { service.save($0) }),
                           settings: settings)
                    .id(id)
                TaskHistory(runs: service.runs(for: id)) { service.clearHistory(for: id) }
            }
            Section {
                Toggle("Open Nemo when I log in", isOn: Binding(get: { launchAtLogin }, set: { enabled in
                    _ = LaunchAtLogin.setEnabled(enabled)
                    launchAtLogin = LaunchAtLogin.isEnabled
                }))
            } footer: {
                SettingsFooter("Tasks run with the same tools as chat, but unattended: they can never run shell commands, send mail or quit apps, and may only use the changing tools you tick for them. Once a task has read mail, notes, files or web pages, its changing tools are blocked for the rest of that run.")
            }
        }
    }

    private func add() {
        let task = ScheduledTask(name: "New Task", prompt: "", schedule: "every weekday at 9am", isEnabled: false)
        service.save(task)
        selection = task.id
    }

    private func deleteSelected() {
        guard let id = selection else { return }
        service.delete(id)
        selection = nil
    }
}

private struct TaskRow: View {
    let task: ScheduledTask
    let isRunning: Bool
    let setEnabled: (Bool) -> Void

    var body: some View {
        HStack {
            Image(systemName: "clock.badge.checkmark")
                .frame(width: 20)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.name.isEmpty ? "Untitled" : task.name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if isRunning { ProgressView().controlSize(.small) }
            Toggle("Enabled", isOn: Binding(get: { task.isEnabled }, set: { setEnabled($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .tag(task.id)
    }

    private var detail: String {
        guard task.parsedSchedule != nil else { return "Schedule not understood" }
        guard task.isEnabled else { return "Paused · \(task.schedule)" }
        guard let next = task.nextRun() else { return task.schedule }
        return "Next \(next.formatted(date: .abbreviated, time: .shortened)) · \(task.schedule)"
    }
}

// MARK: - Editor

private struct TaskEditor: View {
    @Binding var task: ScheduledTask
    let settings: AISettings

    private var tools: [any AgentTool] { AgentServices.activeRegistry.tools.filter { $0.risk != .read } }

    var body: some View {
        Section {
            TextField("Name", text: $task.name)
            TextField("Schedule", text: $task.schedule, prompt: Text("every weekday at 8am, or 0 8 * * 1-5"))
            LabeledContent("Next run") {
                Text(nextRunText).foregroundStyle(task.parsedSchedule == nil ? .orange : .secondary)
            }
            Picker("Model", selection: Binding(get: { task.model?.storageKey }, set: { task.model = $0.flatMap(AIModelRef.init(storageKey:)) })) {
                Text("Default model").tag(String?.none)
                ForEach(settings.configuration.providers.filter(\.runsScheduledTasks)) { provider in
                    Section(provider.name) {
                        ForEach(provider.models, id: \.self) { model in
                            Text(model).tag(String?.some(AIModelRef(providerID: provider.id, modelID: model).storageKey))
                        }
                    }
                }
            }
            Toggle("Save the result as a Note", isOn: $task.deliverToNote)
        } header: {
            Text(task.name.isEmpty ? "Task" : task.name)
        } footer: {
            SettingsFooter("Examples: every 30 minutes · daily at 6pm · every monday and friday at 9am · monthly on the 1st at 9am. Standard five-field cron also works. You get a notification when each run finishes.")
        }
        Section {
            TextEditor(text: $task.prompt)
                .font(.body.monospaced())
                .frame(minHeight: 110)
                .scrollContentBackground(.hidden)
        } header: {
            Text("Prompt")
        } footer: {
            SettingsFooter("What the agent should do each time. It can read your reminders, calendar, mail, notes, files and browser freely; the result is its final reply.")
        }
        Section {
            ForEach(tools, id: \.name) { tool in
                let isDestructive = tool.risk == .destructive
                Toggle(isOn: Binding(get: { task.allowedTools.contains(tool.name) && !isDestructive }, set: { allowed in
                    task.allowedTools.removeAll { $0 == tool.name }
                    if allowed { task.allowedTools.append(tool.name) }
                })) {
                    VStack(alignment: .leading) {
                        Text(tool.title)
                        if isDestructive {
                            Text("Always needs you, so it can't run unattended.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(isDestructive)
            }
        } header: {
            Text("Allowed Actions")
        } footer: {
            SettingsFooter("Reading is always allowed. Tick the changes this task may make on its own; everything else is skipped and reported in the run.")
        }
    }

    private var nextRunText: String {
        guard task.parsedSchedule != nil else { return "Schedule not understood" }
        guard let next = task.nextRun() else { return "Never" }
        return next.formatted(date: .complete, time: .shortened)
    }
}

// MARK: - History

private struct TaskHistory: View {
    let runs: [TaskRun]
    let clear: () -> Void

    var body: some View {
        Section {
            if runs.isEmpty {
                Text("No runs yet").foregroundStyle(.secondary)
            }
            ForEach(runs) { run in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        if let error = run.error {
                            Text(error).foregroundStyle(.orange)
                        }
                        if !run.output.isEmpty {
                            Text(run.output).textSelection(.enabled)
                        }
                        if !run.deniedTools.isEmpty {
                            Text("Blocked: " + run.deniedTools.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    HStack {
                        Image(systemName: symbol(run.status)).foregroundStyle(color(run.status))
                        Text(run.startedAt.formatted(date: .abbreviated, time: .shortened))
                        Spacer()
                        if run.toolCallCount > 0 {
                            Text("\(run.toolCallCount) action\(run.toolCallCount == 1 ? "" : "s")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text("History")
                Spacer()
                Button("Clear", action: clear).controlSize(.small).disabled(runs.isEmpty)
            }
        }
    }

    private func symbol(_ status: TaskRun.Status) -> String {
        switch status {
        case .succeeded: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .skipped: "forward.circle.fill"
        case .cancelled: "stop.circle.fill"
        }
    }

    private func color(_ status: TaskRun.Status) -> Color {
        switch status {
        case .succeeded: .green
        case .failed: .orange
        case .skipped, .cancelled: .secondary
        }
    }
}
