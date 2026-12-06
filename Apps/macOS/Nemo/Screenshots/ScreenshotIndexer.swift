import Foundation
import Observation
import OSLog
import NemoCore

/// Keeps the screenshot text index in step with the screenshots folder. Off until the user turns it on in Settings.
/// Scanning and OCR run on a background task at the lowest priority and stop when the index is switched off, the
/// folder changes or the app quits.
@MainActor
@Observable
final class ScreenshotIndexer {
    static let shared = ScreenshotIndexer()

    enum Phase: Equatable {
        case off
        case idle
        case scanning
        case indexing(done: Int, total: Int)
        /// The folder can't be read (missing, or macOS access was denied).
        case unreadable
    }

    private(set) var phase: Phase = .off
    private(set) var indexedCount = 0
    private(set) var lastIndexed: Date?

    /// Free-text description for the status line in Settings and the launcher.
    var statusText: String {
        switch phase {
        case .off: "Off"
        case .idle: indexedCount == 0 ? "Nothing indexed yet" : "Up to date"
        case .scanning: "Looking for new screenshots…"
        case .indexing(let done, let total): "Indexing \(done)/\(total)…"
        case .unreadable: "Can't read the folder"
        }
    }

    var isBusy: Bool {
        switch phase {
        case .scanning, .indexing: true
        default: false
        }
    }

    private struct Configuration: Equatable {
        var enabled: Bool
        var folder: URL
        var indexAll: Bool
    }

    @ObservationIgnored private var applied: Configuration?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Identifies the current pass. A pass that was replaced or halted must not touch `task` or `phase` when it ends.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var rescanRequested = false
    @ObservationIgnored private var isClearing = false
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    var hasArmedTimer: Bool { debounce != nil }
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var defaultsObserver: NSObjectProtocol?
    @ObservationIgnored private var openedStore: ScreenshotIndexStore?
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Screenshots")

    var store: ScreenshotIndexStore? {
        if let openedStore { return openedStore }
        do {
            openedStore = try ScreenshotIndexStore(directory: AppPaths.screenshotIndexDirectory)
        } catch {
            logger.error("Opening the screenshot index failed: \(String(describing: error), privacy: .public)")
        }
        return openedStore
    }

    var folder: URL { ScreenshotFolder.current }

    private static var isEnabled: Bool { UserDefaults.standard.bool(forKey: Preferences.Key.screenshotIndexEnabled) }

    private var currentConfiguration: Configuration {
        Configuration(enabled: Self.isEnabled, folder: ScreenshotFolder.current,
                      indexAll: UserDefaults.standard.bool(forKey: Preferences.Key.screenshotIndexAll))
    }

    // MARK: Lifecycle

    /// Begins following the preferences; safe to call more than once.
    func start() {
        guard defaultsObserver == nil else { return }
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.preferencesChanged() }
        }
        preferencesChanged()
    }

    func stop() {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        halt()
        applied = nil
    }

    /// Looks for new or changed screenshots now (the launcher opening or a folder change).
    func rescan() {
        guard Self.isEnabled else { return }
        if watcher == nil { watch(folder) }
        runPass()
    }

    /// Forgets everything and reads every screenshot again.
    func reindex() {
        clearIndex(thenRescan: true)
    }

    /// Deletes the stored text of every screenshot.
    func clearIndex(thenRescan: Bool = false) {
        isClearing = true
        task?.cancel()
        let running = task
        Task { @MainActor in
            await running?.value
            do { try store?.clear() } catch { logger.error("Clearing the index failed: \(String(describing: error), privacy: .public)") }
            isClearing = false
            refreshCounts()
            if thenRescan { rescan() }
        }
    }

    // MARK: Following preferences, the folder and the clock

    private func preferencesChanged() {
        let configuration = currentConfiguration
        guard configuration != applied else { return }
        applied = configuration
        halt()
        guard configuration.enabled else {
            phase = .off
            return
        }
        refreshCounts()
        phase = .idle
        watch(configuration.folder)
        runPass()
    }

    private func halt() {
        task?.cancel()
        task = nil
        generation += 1
        rescanRequested = false
        debounce?.cancel()
        debounce = nil
        watcher?.cancel()
        watcher = nil
    }

    private func watch(_ folder: URL) {
        var descriptor = open(folder.path(percentEncoded: false), O_EVTONLY)
        // A missing folder can reappear without launching Nemo again. Watch its parent until then.
        if descriptor < 0 { descriptor = open(folder.deletingLastPathComponent().path(percentEncoded: false), O_EVTONLY) }
        guard descriptor >= 0 else { return }
        let watchedDescriptor = descriptor
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: watchedDescriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.folderChanged() }
        }
        source.setCancelHandler { close(watchedDescriptor) }
        source.resume()
        watcher = source
    }

    /// Screenshots arrive as a burst of writes, so wait for things to settle.
    private func folderChanged() {
        debounce?.cancel()
        debounce = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.debounce = nil
            self.watcher?.cancel()
            self.watcher = nil
            self.rescan()
        }
    }

    // MARK: Indexing

    private func runPass() {
        guard !isClearing else { return }
        guard task == nil else {
            rescanRequested = true
            return
        }
        guard let store else { return }
        let configuration = currentConfiguration
        guard configuration.enabled else { return }
        phase = .scanning
        let filter = ScreenshotFilter(indexAll: configuration.indexAll)
        let folder = configuration.folder
        generation += 1
        let pass = generation
        task = Task.detached(priority: .background) { [indexer = self] in
            let outcome = await Self.pass(store: store, folder: folder, filter: filter) { done, total in
                await indexer.report(pass: pass, done: done, total: total)
            }
            await indexer.finish(pass: pass, outcome)
        }
    }

    private enum Outcome { case finished, unreadable, cancelled }

    private func report(pass: Int, done: Int, total: Int) {
        guard pass == generation else { return }
        phase = .indexing(done: done, total: total)
        if done % 10 == 0 { refreshCounts() }
    }

    private func finish(pass: Int, _ outcome: Outcome) {
        guard pass == generation else { return }
        task = nil
        refreshCounts()
        switch outcome {
        case .finished: phase = Self.isEnabled ? .idle : .off
        case .unreadable: phase = .unreadable
        case .cancelled: phase = Self.isEnabled ? .idle : .off
        }
        if rescanRequested, outcome != .cancelled {
            rescanRequested = false
            runPass()
        }
    }

    private func refreshCounts() {
        indexedCount = (try? store?.count()) ?? 0
        lastIndexed = (try? store?.lastIndexed()) ?? nil
    }

    /// One scan-and-OCR pass. Runs off the main thread and checks for cancellation between images.
    private nonisolated static func pass(
        store: ScreenshotIndexStore,
        folder: URL,
        filter: ScreenshotFilter,
        progress: @Sendable (Int, Int) async -> Void
    ) async -> Outcome {
        let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Screenshots")
        let plan: ScreenshotIndexPlan
        do {
            let onDisk = try ScreenshotScanner.scan(folder: folder, filter: filter)
            plan = ScreenshotDiff.plan(indexed: try store.files(), onDisk: onDisk)
            try store.apply(plan)
        } catch is CancellationError {
            return .cancelled
        } catch let error as CocoaError where error.code == .fileReadNoPermission || error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            logger.notice("Can't read the screenshots folder: \(String(describing: error), privacy: .public)")
            return .unreadable
        } catch {
            logger.error("Scanning screenshots failed: \(String(describing: error), privacy: .public)")
            return .unreadable
        }

        let total = plan.toIndex.count
        for (position, file) in plan.toIndex.enumerated() {
            if Task.isCancelled { return .cancelled }
            await progress(position + 1, total)
            let handle = VisionTextRecognizer.Handle()
            let result: Result<String, Error> = await withTaskCancellationHandler {
                Result { try VisionTextRecognizer.recognizeText(at: URL(filePath: file.path), handle: handle) }
            } onCancel: {
                handle.cancel()
            }
            switch result {
            case .success(let text):
                try? store.upsert(file, text: text)
            case .failure(let error):
                if case VisionTextRecognizer.Failure.cancelled = error { return .cancelled }
                // A file deleted mid-pass is picked up by the next scan; anything else unreadable is remembered.
                if FileManager.default.fileExists(atPath: file.path) {
                    logger.notice("Couldn't read text from \((file.name), privacy: .private)")
                    try? store.upsert(file, text: "", failed: true)
                }
            }
        }
        return Task.isCancelled ? .cancelled : .finished
    }
}
