import SwiftUI
import NemoCore

/// `timer` (or `tm`): start timers from natural language (`25m tea`, `1h30m`, `1:30`, `at 15:30`), manage the
/// running ones, and use the stopwatch.
@MainActor
final class TimerScopeProvider: ScopeProvider {
    let scope = SearchScope.timer
    private let service = TimerService.shared
    private var parsed: [String: (seconds: TimeInterval, label: String)] = [:]

    private static let stopwatchKey = "timer:stopwatch"
    private static let newKey = "timer:new"

    func search(_ query: String) async -> [ResultSection] {
        parsed = [:]
        var text = query.trimmingCharacters(in: .whitespaces)
        if text.lowercased().hasPrefix("timer ") { text = String(text.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        let now = Date.now
        let intent = TimerParser.parse(text, now: now)
        var sections: [ResultSection] = []

        if case .timer(let seconds, let label) = intent {
            parsed[Self.newKey] = (seconds, label)
            let title = label.isEmpty ? "Start \(DurationFormatter.spoken(seconds)) timer" : "Start \(DurationFormatter.spoken(seconds)) timer: \(label)"
            let ends = now.addingTimeInterval(seconds).formatted(date: .omitted, time: .shortened)
            sections.append(ResultSection("New", items: [
                SearchItem(stableKey: Self.newKey, title: title, subtitle: "Rings at \(ends)", subtype: .systemCommand,
                           target: .command(id: Self.newKey), symbolName: "timer"),
            ]))
        }

        let needle = text.lowercased()
        let filtering = intent == nil && !needle.isEmpty
        let board = service.board
        let timers = board.timers.filter { !filtering || $0.title.lowercased().contains(needle) }
        let active = timers.filter(\.isActive).sorted { $0.remaining(at: now) < $1.remaining(at: now) }
        if !active.isEmpty {
            sections.append(ResultSection("Running", items: active.map { item(for: $0, now: now) }))
        }
        if intent == .stopwatch || !filtering || "stopwatch".contains(needle) {
            sections.append(ResultSection("Stopwatch", items: [stopwatchItem(board.stopwatch, now: now)]))
        }
        let done = timers.filter { !$0.isActive }.sorted { $0.endDate > $1.endDate }
        if !done.isEmpty {
            sections.append(ResultSection("Finished", items: done.map { item(for: $0, now: now) }))
        }
        return sections
    }

    private func item(for timer: NemoTimer, now: Date) -> SearchItem {
        let state: String
        let accessory: String?
        switch timer.state {
        case .running:
            state = "Running · rings at \(timer.endDate.formatted(date: .omitted, time: .shortened))"
            accessory = DurationFormatter.clock(timer.remaining(at: now))
        case .paused:
            state = "Paused"
            accessory = DurationFormatter.clock(timer.remaining(at: now))
        case .finished:
            state = "Finished at \(timer.endDate.formatted(date: .omitted, time: .shortened))"
            accessory = nil
        case .missed:
            state = "Missed · finished at \(timer.endDate.formatted(date: .omitted, time: .shortened))"
            accessory = nil
        }
        return SearchItem(stableKey: "timer:\(timer.id.uuidString)", title: timer.title, subtitle: state, subtype: .systemCommand,
                          target: .command(id: timer.id.uuidString), symbolName: timer.isActive ? "timer" : "bell.badge", accessory: accessory)
    }

    private func stopwatchItem(_ watch: Stopwatch, now: Date) -> SearchItem {
        let state = watch.isRunning ? "Running" : (watch.isIdle ? "Ready" : "Stopped")
        return SearchItem(stableKey: Self.stopwatchKey, title: "Stopwatch", subtitle: state, subtype: .systemCommand,
                          target: .command(id: Self.stopwatchKey), symbolName: "stopwatch",
                          accessory: watch.isIdle ? nil : DurationFormatter.stopwatch(watch.elapsed(at: now)))
    }

    private func id(of item: SearchItem) -> UUID? {
        guard item.stableKey.hasPrefix("timer:") else { return nil }
        return UUID(uuidString: String(item.stableKey.dropFirst("timer:".count)))
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        if item.stableKey == Self.newKey { return "Start Timer" }
        if item.stableKey == Self.stopwatchKey { return service.board.stopwatch.isRunning ? "Stop" : "Start" }
        guard let id = id(of: item), let timer = service.board.timer(id) else { return nil }
        switch timer.state {
        case .running: return "Pause"
        case .paused: return "Resume"
        case .finished, .missed: return "Restart"
        }
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        if let request = parsed[item.stableKey], item.stableKey == Self.newKey {
            if service.startTimer(seconds: request.seconds, label: request.label) != nil {
                HUD.show("Timer started: \(DurationFormatter.spoken(request.seconds))", symbol: "timer")
                context.setQuery("")
            } else {
                HUD.show("Couldn't start timer", symbol: "exclamationmark.triangle.fill")
            }
            return true
        }
        if item.stableKey == Self.stopwatchKey {
            service.board.stopwatch.isRunning ? service.stopStopwatch() : service.startStopwatch()
            context.refresh()
            return true
        }
        guard let id = id(of: item), let timer = service.board.timer(id) else { return false }
        switch timer.state {
        case .running: service.pause(id)
        case .paused: service.resume(id)
        case .finished, .missed: service.restart(id)
        }
        context.refresh()
        return true
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        if item.stableKey == Self.stopwatchKey {
            let watch = service.board.stopwatch
            var actions: [LauncherAction] = []
            if watch.isRunning {
                actions.append(LauncherAction(id: "lap", title: "Lap", symbol: "flag.fill", shortcut: "⌘L") { [service] in
                    service.lapStopwatch(); context.refresh()
                })
            }
            if !watch.isIdle {
                actions.append(LauncherAction(id: "reset", title: "Reset Stopwatch", symbol: "arrow.counterclockwise", shortcut: "⌘R") { [service] in
                    service.resetStopwatch(); context.refresh()
                })
            }
            return actions
        }
        guard let timerID = id(of: item), let timer = service.board.timer(timerID) else { return [] }
        var actions: [LauncherAction] = []
        if timer.isActive {
            actions.append(LauncherAction(id: "plus1", title: "Add 1 Minute", symbol: "plus", shortcut: "⌘1") { [service] in
                service.add(60, to: timerID); context.refresh()
            })
            actions.append(LauncherAction(id: "plus5", title: "Add 5 Minutes", symbol: "plus.circle", shortcut: "⌘5") { [service] in
                service.add(300, to: timerID); context.refresh()
            })
        }
        actions.append(LauncherAction(id: "restart", title: "Restart", symbol: "arrow.counterclockwise", shortcut: "⌘R") { [service] in
            service.restart(timerID); context.refresh()
        })
        actions.append(LauncherAction(id: "cancel", title: timer.isActive ? "Cancel Timer" : "Remove", symbol: "xmark.circle", shortcut: "⌃X") { [service] in
            service.cancel(timerID); context.refresh()
        })
        return actions
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        if item.stableKey == Self.stopwatchKey {
            return AnyView(StopwatchDetailView(service: service, refresh: context.refresh))
        }
        guard let timerID = id(of: item) else { return nil }
        return AnyView(TimerDetailView(service: service, id: timerID, refresh: context.refresh))
    }
}

private struct TimerDetailView: View {
    let service: TimerService
    let id: UUID
    let refresh: @MainActor () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            VStack(spacing: 14) {
                if let timer = service.board.timer(id) {
                    Text(timer.title).font(.system(size: 15, weight: .medium)).lineLimit(2)
                    Text(timer.isActive ? DurationFormatter.clock(timer.remaining(at: timeline.date)) : "Done")
                        .font(.system(size: 44, weight: .light, design: .rounded).monospacedDigit())
                    ProgressView(value: progress(of: timer, at: timeline.date)).padding(.horizontal, 24)
                    Text(timer.state == .paused ? "Paused" : "of \(DurationFormatter.spoken(timer.duration))")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    Text("Timer removed").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func progress(of timer: NemoTimer, at now: Date) -> Double {
        guard timer.duration > 0 else { return 1 }
        return timer.isActive ? min(1, max(0, 1 - timer.remaining(at: now) / timer.duration)) : 1
    }
}

private struct StopwatchDetailView: View {
    let service: TimerService
    let refresh: @MainActor () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
            let watch = service.board.stopwatch
            VStack(spacing: 12) {
                Text(DurationFormatter.stopwatch(watch.elapsed(at: timeline.date)))
                    .font(.system(size: 40, weight: .light, design: .rounded).monospacedDigit())
                HStack {
                    Button(watch.isRunning ? "Stop" : "Start") {
                        watch.isRunning ? service.stopStopwatch() : service.startStopwatch()
                        refresh()
                    }
                    Button("Lap") { service.lapStopwatch(); refresh() }.disabled(!watch.isRunning)
                    Button("Reset") { service.resetStopwatch(); refresh() }.disabled(watch.isIdle)
                }
                let splits = watch.lapSplits
                if !splits.isEmpty {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(Array(splits.enumerated().reversed()), id: \.offset) { index, split in
                                HStack {
                                    Text("Lap \(index + 1)").foregroundStyle(.secondary)
                                    Spacer()
                                    Text(DurationFormatter.stopwatch(split)).monospacedDigit()
                                }
                                .font(.system(size: 12))
                            }
                        }
                        .padding(.horizontal, 24)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 20)
        }
    }
}
