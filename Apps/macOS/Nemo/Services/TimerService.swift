import AppKit
import OSLog
import UserNotifications
import NemoCore

/// Timers and the stopwatch. Timers keep absolute end dates, are saved on every change and survive sleep and
/// relaunch. Each running timer also has a scheduled system notification, so it still rings if Nemo is not running.
@MainActor
final class TimerService: StatusContributor {
    static let shared = TimerService()
    nonisolated static let notificationPrefix = "nemo.timer."
    static let didChange = Notification.Name("NemoTimersDidChange")

    private(set) var board = TimerBoard()
    private let store = JSONFileStore<TimerBoard>(url: AppPaths.supportDirectory.appending(path: "timers.json"))
    private var expiryTimer: Timer?
    private var wakeObserver: (any NSObjectProtocol)?
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Timers")

    func start() {
        board = store.load() ?? TimerBoard()
        let now = Date.now
        let missed = board.expireMissed(at: now)
        board.prune(at: now)
        save()
        if !missed.isEmpty { notifyMissed(missed) }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        for timer in board.timers where timer.state == .running { schedule(timer) }
        scheduleExpiry()
        StatusItemCoordinator.shared.update()
    }

    // MARK: Commands

    @discardableResult
    func startTimer(seconds: TimeInterval, label: String = "") -> NemoTimer? {
        guard let timer = board.start(seconds: seconds, label: label, now: .now) else { return nil }
        schedule(timer)
        changed()
        return timer
    }

    func pause(_ id: UUID) { cancelNotification(id); board.pause(id, now: .now); changed() }

    func resume(_ id: UUID) {
        board.resume(id, now: .now)
        if let timer = board.timer(id) { schedule(timer) }
        changed()
    }

    func cancel(_ id: UUID) { cancelNotification(id); board.cancel(id); changed() }

    func restart(_ id: UUID) {
        board.restart(id, now: .now)
        if let timer = board.timer(id) { schedule(timer) }
        changed()
    }

    func add(_ seconds: TimeInterval, to id: UUID) {
        board.add(seconds, to: id, now: .now)
        if let timer = board.timer(id), timer.state == .running { schedule(timer) }
        changed()
    }

    func dismissFinished() { board.dismissFinished(); changed() }

    func startStopwatch() { board.stopwatch.start(at: .now); changed() }
    func stopStopwatch() { board.stopwatch.stop(at: .now); changed() }
    func lapStopwatch() { board.stopwatch.lap(at: .now); changed() }
    func resetStopwatch() { board.stopwatch.reset(); changed() }

    // MARK: State

    private func changed() {
        save()
        scheduleExpiry()
        StatusItemCoordinator.shared.update()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func save() { store.save(board) }

    /// Fires `tick` at the next end date, so expiry doesn't depend on the status item's ticker.
    private func scheduleExpiry() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard let next = board.nextRunning() else { return }
        let delay = max(0.05, next.endDate.timeIntervalSinceNow)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        expiryTimer = timer
    }

    private func tick() {
        let finished = board.expire(at: .now)
        if !finished.isEmpty {
            save()
            for timer in finished { announce(timer) }
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
        scheduleExpiry()
        StatusItemCoordinator.shared.update()
    }

    // MARK: Notifications

    private func notificationID(_ id: UUID) -> String { Self.notificationPrefix + id.uuidString }

    private func schedule(_ timer: NemoTimer) {
        let remaining = timer.remaining(at: .now)
        guard remaining > 0.5 else { return }
        let center = UNUserNotificationCenter.current()
        let request = UNNotificationRequest(
            identifier: notificationID(timer.id),
            content: content(title: "Timer finished", body: timer.title),
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: remaining, repeats: false)
        )
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    private func cancelNotification(_ id: UUID) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationID(id)])
        center.removeDeliveredNotifications(withIdentifiers: [notificationID(id)])
    }

    private func content(title: String, body: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        return content
    }

    /// The scheduled notification rings for timers that run out while Nemo is open; here we only add the HUD.
    private func announce(_ timer: NemoTimer) {
        logger.info("Timer finished")
        HUD.show("\(timer.title) finished", symbol: "timer", duration: 4)
    }

    private func notifyMissed(_ missed: [NemoTimer]) {
        let center = UNUserNotificationCenter.current()
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let delivered = Set(await center.deliveredNotifications().map(\.request.identifier))
            for timer in missed where !delivered.contains(notificationID(timer.id)) {
                let request = UNNotificationRequest(identifier: notificationID(timer.id) + ".missed",
                                                    content: content(title: "Missed timer", body: "\(timer.title) finished while Nemo was closed."),
                                                    trigger: nil)
                try? await center.add(request)
            }
        }
    }

    // MARK: StatusContributor

    func contribute(to inputs: inout StatusInputs, now: Date) {
        let running = board.timers.filter { $0.state == .running }
        guard let next = running.min(by: { $0.endDate < $1.endDate }) else { return }
        inputs.timerRemaining = next.remaining(at: now)
        inputs.timerLabel = next.label
        inputs.otherTimers = running.count - 1
    }

    func menuItems(now: Date) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for timer in board.activeTimers.sorted(by: { $0.remaining(at: now) < $1.remaining(at: now) }) {
            let paused = timer.state == .paused
            let title = "\(timer.title) — \(DurationFormatter.clock(timer.remaining(at: now)))\(paused ? " (paused)" : "")"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            submenu.addItem(ClosureMenuItem(title: paused ? "Resume" : "Pause", symbol: paused ? "play.fill" : "pause.fill") { [weak self] in
                paused ? self?.resume(timer.id) : self?.pause(timer.id)
            })
            submenu.addItem(ClosureMenuItem(title: "Add 1 Minute", symbol: "plus") { [weak self] in self?.add(60, to: timer.id) })
            submenu.addItem(ClosureMenuItem(title: "Add 5 Minutes", symbol: "plus") { [weak self] in self?.add(300, to: timer.id) })
            submenu.addItem(ClosureMenuItem(title: "Cancel Timer", symbol: "xmark") { [weak self] in self?.cancel(timer.id) })
            item.submenu = submenu
            item.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
            items.append(item)
        }
        let watch = board.stopwatch
        if watch.isRunning {
            items.append(ClosureMenuItem(title: "Stopwatch \(DurationFormatter.stopwatch(watch.elapsed(at: now))) — Stop", symbol: "stopwatch") { [weak self] in
                self?.stopStopwatch()
            })
        }
        return items
    }
}
