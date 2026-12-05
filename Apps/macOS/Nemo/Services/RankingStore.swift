import Foundation
import Observation
import OSLog
import NemoCore

/// Owns launch history and aliases, persisting both to Application Support.
@MainActor
@Observable
final class RankingStore {
    private(set) var state: RankingState
    private(set) var aliases: AliasStore

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "RankingStore")

    init() {
        var state = RankingState.load(from: AppPaths.ranking)
        state.prune()
        self.state = state
        self.aliases = AliasStore.load(from: AppPaths.aliases)
    }

    func recordLaunch(_ item: SearchItem, query: String) {
        state.recordLaunch(stableKey: item.stableKey, query: query)
        scheduleSave()
    }

    func reset(_ item: SearchItem) {
        state.reset(stableKey: item.stableKey)
        scheduleSave()
    }

    func hasHistory(_ item: SearchItem) -> Bool {
        state.entries[item.stableKey] != nil
    }

    func alias(for stableKey: String) -> String? {
        aliases[stableKey]
    }

    func setAlias(_ alias: String?, for stableKey: String) {
        aliases[stableKey] = alias
        scheduleSave()
    }

    /// Writes immediately; used on quit.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        persist()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    private func persist() {
        do {
            try state.save(to: AppPaths.ranking)
            try aliases.save(to: AppPaths.aliases)
        } catch {
            logger.error("Failed to save ranking: \(error.localizedDescription, privacy: .public)")
        }
    }
}
