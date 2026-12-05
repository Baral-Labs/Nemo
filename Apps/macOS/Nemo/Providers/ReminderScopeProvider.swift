import AppKit
import SwiftUI
@preconcurrency import EventKit
import NemoCore

/// Reminders scope: incomplete reminders grouped by due date. Typing also offers to create a reminder parsed
/// from the query ("Call mom tomorrow at 5pm !! #Family").
@MainActor
final class ReminderScopeProvider: ScopeProvider {
    let scope = SearchScope.reminders

    private var reminders: [String: ReminderCandidate] = [:]
    private var cache: [ReminderCandidate]?
    /// Bumped when the store changes, so a fetch that started before the change isn't cached.
    private var generation = 0
    private var loading: (generation: Int, task: Task<[ReminderCandidate], Never>)?
    private var lastQuery = ""
    private static let createKey = "reminder.create"

    init() {
        AgendaStore.shared.onChange { [weak self] in self?.invalidate() }
    }

    private func invalidate() {
        cache = nil
        loading = nil
        generation += 1
    }

    func search(_ query: String) async -> [ResultSection] {
        guard await AgendaStore.shared.ensureAccess(to: .reminder) else {
            return [ResultSection("Reminders", items: [AgendaStore.accessItem(for: .reminder)])]
        }
        let all = await loadAll()
        guard !Task.isCancelled else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        lastQuery = trimmed
        let now = Date.now
        let matches = AgendaSearch.reminders(all, query: trimmed)
        reminders = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var sections: [ResultSection] = []
        if !trimmed.isEmpty, let create = createItem(for: trimmed, now: now) {
            sections.append(ResultSection("Create", items: [create]))
        }
        sections += AgendaSearch.reminderSections(matches, now: now).map { section in
            ResultSection(section.title, items: section.items.map { reminder in
                let item = reminder.searchItem(now: now)
                AgendaColors.shared.set(reminder.listColor, for: item.stableKey)
                return item
            })
        }
        return sections
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        item.stableKey == Self.createKey ? "Create Reminder" : nil
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        guard item.stableKey == Self.createKey else { return false }
        if create(ReminderDraft.parse(lastQuery)) {
            context.close()
        } else {
            NSSound.beep()
        }
        return true
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let reminder = reminder(for: item) else { return [] }
        var actions = [
            LauncherAction(id: "complete", title: "Mark as Completed", symbol: "checkmark.circle", shortcut: "⌘D") { [weak self] in
                self?.complete(reminder.id, context: context)
            },
        ]
        if let url = reminder.url {
            actions.append(LauncherAction(id: "openURL", title: "Open URL", symbol: "safari", shortcut: "⌘O") {
                context.open(ContactLinks.web(url))
            })
        }
        return actions
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        if item.stableKey == Self.createKey {
            let draft = ReminderDraft.parse(lastQuery)
            let list = list(for: draft.listHint)
            let preview = ReminderCandidate(
                id: "", title: draft.title, list: list?.title ?? "", listColor: AgendaStore.hex(list?.cgColor),
                due: draft.due, dueHasTime: draft.dueHasTime, priority: draft.priority.rawValue
            )
            return AnyView(ReminderDetailView(reminder: preview, isDraft: true, context: context))
        }
        guard let reminder = reminder(for: item) else { return nil }
        return AnyView(ReminderDetailView(reminder: reminder, isDraft: false, context: context))
    }

    private func reminder(for item: SearchItem) -> ReminderCandidate? {
        guard item.stableKey.hasPrefix("reminder:") else { return nil }
        return reminders[String(item.stableKey.dropFirst("reminder:".count))]
    }

    // MARK: Creating and completing

    private func createItem(for query: String, now: Date) -> SearchItem? {
        let draft = ReminderDraft.parse(query)
        guard !draft.title.isEmpty else { return nil }
        let details = [
            draft.due.map { AgendaSearch.dueText($0, hasTime: draft.dueHasTime, now: now) },
            list(for: draft.listHint)?.title,
        ].compactMap { $0 }
        return SearchItem(
            stableKey: Self.createKey,
            title: "Create “\(draft.title)”",
            subtitle: details.isEmpty ? nil : details.joined(separator: " · "),
            subtype: .reminder,
            target: .command(id: Self.createKey),
            symbolName: "plus.circle",
            accessory: draft.priority == .none ? nil : draft.priority.marks
        )
    }

    /// The list named by `hint` (case-insensitive prefix), or the default list.
    private func list(for hint: String?) -> EKCalendar? {
        let store = AgendaStore.shared.store
        if let hint = hint?.lowercased(), !hint.isEmpty {
            let lists = store.calendars(for: .reminder)
            if let match = lists.first(where: { $0.title.lowercased() == hint }) ?? lists.first(where: { $0.title.lowercased().hasPrefix(hint) }) {
                return match
            }
        }
        return store.defaultCalendarForNewReminders()
    }

    private func create(_ draft: ReminderDraft) -> Bool {
        let store = AgendaStore.shared.store
        guard !draft.title.isEmpty, let list = list(for: draft.listHint) else { return false }
        let reminder = EKReminder(eventStore: store)
        reminder.title = draft.title
        reminder.calendar = list
        reminder.priority = draft.priority.rawValue
        if let due = draft.due {
            let units: Set<Calendar.Component> = draft.dueHasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
            reminder.dueDateComponents = Calendar.current.dateComponents(units, from: due)
            if draft.dueHasTime { reminder.addAlarm(EKAlarm(absoluteDate: due)) }
        }
        do {
            try store.save(reminder, commit: true)
            invalidate()
            AgendaStore.shared.logger.info("Created reminder in \(list.title, privacy: .private)")
            return true
        } catch {
            AgendaStore.shared.logger.error("Creating reminder failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func complete(_ id: String, context: ScopeActionContext) {
        let store = AgendaStore.shared.store
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return NSSound.beep() }
        reminder.isCompleted = true
        do {
            try store.save(reminder, commit: true)
            invalidate()
            context.refresh()
        } catch {
            AgendaStore.shared.logger.error("Completing reminder failed: \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }

    // MARK: Loading

    private func loadAll() async -> [ReminderCandidate] {
        if let cache { return cache }
        if let loading, loading.generation == generation { return await loading.task.value }
        let store = AgendaStore.shared.store
        let started = ContinuousClock.now
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let current = generation
        let task = Task<[ReminderCandidate], Never> {
            await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { reminders in
                    continuation.resume(returning: (reminders ?? []).map(Self.candidate))
                }
            }
        }
        loading = (current, task)
        let loaded = await task.value
        AgendaStore.shared.logger.info("Loaded \(loaded.count) reminders in \(ContinuousClock.now - started)")
        if generation == current {
            cache = loaded
            loading = nil
        }
        return loaded
    }

    private nonisolated static func candidate(_ reminder: EKReminder) -> ReminderCandidate {
        let components = reminder.dueDateComponents
        let hasTime = components?.hour != nil && components?.hour != NSDateComponentUndefined
        let due = components.flatMap { components -> Date? in
            var components = components
            if components.calendar == nil { components.calendar = Calendar.current }
            return components.date
        }
        return ReminderCandidate(
            id: reminder.calendarItemIdentifier,
            title: reminder.title ?? "",
            list: reminder.calendar?.title ?? "",
            listColor: AgendaStore.hex(reminder.calendar?.cgColor),
            due: due,
            dueHasTime: hasTime,
            priority: reminder.priority,
            notes: reminder.notes ?? "",
            url: reminder.url?.absoluteString,
            isCompleted: reminder.isCompleted
        )
    }
}

struct ReminderDetailView: View {
    let reminder: ReminderCandidate
    /// A preview of the reminder the query would create.
    let isDraft: Bool
    let context: ScopeActionContext

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    if isDraft {
                        Text("NEW REMINDER")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(reminder.title)
                        .font(.system(size: 17, weight: .semibold))
                        .textSelection(.enabled)
                    if !reminder.list.isEmpty {
                        HStack(spacing: 6) {
                            Circle()
                                .strokeBorder(Color(hex: reminder.listColor), lineWidth: 1.6)
                                .frame(width: 10, height: 10)
                            Text(reminder.list)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                if let due = reminder.due {
                    DetailRow(label: reminder.isOverdue(at: .now) ? "overdue" : "due",
                              value: AgendaSearch.dueText(due, hasTime: reminder.dueHasTime, now: .now),
                              symbol: "calendar", context: context)
                } else if isDraft {
                    DetailRow(label: "due", value: "None — add a date like “tomorrow 5pm”", symbol: "calendar", context: context)
                }
                if reminder.priorityLevel != .none {
                    DetailRow(label: "priority", value: "\(reminder.priorityLevel.title) \(reminder.priorityLevel.marks)", symbol: "exclamationmark", context: context)
                } else if isDraft {
                    DetailRow(label: "priority", value: "None — add !, !! or !!!", symbol: "exclamationmark", context: context)
                }
                if isDraft {
                    Text("Add #list to choose a list. Press ↵ to create.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if let url = reminder.url {
                    DetailRow(label: "url", value: url, symbol: "link", link: ContactLinks.web(url), context: context)
                }
                if !reminder.notes.isEmpty {
                    DetailRow(label: "notes", value: reminder.notes.trimmingCharacters(in: .whitespacesAndNewlines), symbol: "note.text", context: context)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }
}
