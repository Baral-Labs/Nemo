import AppKit
import OSLog
import NemoCore
import UniformTypeIdentifiers

/// Files scope backed by the Spotlight index (`NSMetadataQuery`).
@MainActor
final class FileScopeProvider: ScopeProvider {
    let scope = SearchScope.files

    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Files")
    private let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    /// Spotlight returns results sorted by recency; ranking only looks at this many.
    private static let candidateLimit = 600

    func search(_ query: String) async -> [ResultSection] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.count < FileSearch.minimumQueryLength {
            let recents = await recentFiles()
            return [ResultSection("Recent Files", items: recents.map { $0.searchItem(home: home) })]
        }

        // Debounce: a newer keystroke cancels this task before Spotlight is queried.
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return [] }

        let terms = FileSearch.terms(trimmed)
        let subpredicates = terms.map {
            NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, FileSearch.likePattern($0))
        }
        // NSMetadataQuery throws on a compound predicate with fewer than two subpredicates.
        let predicate = subpredicates.count == 1
            ? subpredicates[0]
            : NSCompoundPredicate(andPredicateWithSubpredicates: subpredicates)
        let started = ContinuousClock.now
        let candidates = await SpotlightQuery.run(
            predicate: predicate,
            scopes: [NSMetadataQueryLocalComputerScope],
            limit: Self.candidateLimit
        )
        guard !Task.isCancelled else { return [] }
        let ranked = FileSearch.rank(candidates, query: trimmed, excluded: Preferences.excludedFolders)
        logger.info("Files '\(trimmed, privacy: .private)': \(candidates.count) candidates in \(ContinuousClock.now - started)")
        return [ResultSection("Files", items: ranked.map { $0.searchItem(home: home) })]
    }

    private func recentFiles() async -> [FileCandidate] {
        let since = Date().addingTimeInterval(-14 * 24 * 3600) as NSDate
        let predicate = NSPredicate(
            format: "%K > %@ AND %K != %@",
            "kMDItemLastUsedDate", since,
            NSMetadataItemContentTypeKey, UTType.applicationBundle.identifier
        )
        let candidates = await SpotlightQuery.run(predicate: predicate, scopes: [NSMetadataQueryUserHomeScope], limit: 80)
        let excluded = Preferences.excludedFolders
        return Array(candidates.filter { !FileSearch.isNoise($0.path, excluded: excluded) }.prefix(20))
    }

    /// Name matches first, then a "Contents" section once Spotlight's text search finishes.
    func searchUpdates(_ query: String) -> AsyncStream<[ResultSection]> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                let names = await self.search(query)
                guard !Task.isCancelled else { return continuation.finish() }
                continuation.yield(names)
                let shown = Set(names.flatMap(\.results).compactMap { result -> String? in
                    if case .file(let path) = result.item.target { return path }
                    return nil
                })
                if let contents = await self.contentSection(query, shown: shown), !Task.isCancelled {
                    continuation.yield(names + [contents])
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func contentSection(_ query: String, shown: Set<String>) async -> ResultSection? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard Preferences.fileContentSearch, let queryString = FileSearch.contentQueryString(trimmed),
              let predicate = NSPredicate(fromMetadataQueryString: queryString) else { return nil }
        let started = ContinuousClock.now
        let candidates = await SpotlightQuery.run(predicate: predicate, scopes: [NSMetadataQueryUserHomeScope], limit: 300)
        guard !Task.isCancelled else { return nil }
        let results = FileSearch.contentResults(candidates, excludingPaths: shown, excluded: Preferences.excludedFolders)
        logger.info("File contents: \(candidates.count) candidates in \(ContinuousClock.now - started)")
        return results.isEmpty ? nil : ResultSection("Contents", items: results.map { $0.searchItem(home: home) })
    }
}

/// One-shot `NSMetadataQuery` that returns the initially gathered results, most recently used first.
@MainActor
enum SpotlightQuery {
    static func run(predicate: NSPredicate, scopes: [String], limit: Int) async -> [FileCandidate] {
        let runner = Runner(predicate: predicate, scopes: scopes, limit: limit)
        return await withTaskCancellationHandler {
            await runner.run()
        } onCancel: {
            Task { @MainActor in runner.complete(with: []) }
        }
    }

    /// Owns the query and resumes its continuation exactly once.
    @MainActor
    private final class Runner {
        private let query = NSMetadataQuery()
        private let limit: Int
        private var token: (any NSObjectProtocol)?
        private var continuation: CheckedContinuation<[FileCandidate], Never>?
        private var isDone = false

        init(predicate: NSPredicate, scopes: [String], limit: Int) {
            self.limit = limit
            query.predicate = predicate
            query.searchScopes = scopes
            query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        }

        func run() async -> [FileCandidate] {
            await withCheckedContinuation { continuation in
                guard !isDone else {
                    continuation.resume(returning: [])
                    return
                }
                self.continuation = continuation
                token = NotificationCenter.default.addObserver(
                    forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.complete(with: self.collect())
                    }
                }
                // Start outside the task's synchronous context; the query gathers on the main run loop.
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.isDone else { return }
                        if !self.query.start() { self.complete(with: []) }
                    }
                }
            }
        }

        func complete(with candidates: [FileCandidate]) {
            guard !isDone else { return }
            isDone = true
            query.stop()
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
            continuation?.resume(returning: candidates)
            continuation = nil
        }

        private func collect() -> [FileCandidate] {
            query.disableUpdates()
            defer { query.enableUpdates() }
            let count = min(query.resultCount, limit)
            var candidates: [FileCandidate] = []
            candidates.reserveCapacity(count)
            for index in 0..<count {
                guard let item = query.result(at: index) as? NSMetadataItem,
                      let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
                let types = item.value(forAttribute: "kMDItemContentTypeTree") as? [String] ?? []
                candidates.append(FileCandidate(
                    path: path,
                    name: item.value(forAttribute: NSMetadataItemFSNameKey) as? String,
                    isFolder: types.contains(UTType.folder.identifier) && !types.contains(UTType.package.identifier),
                    lastUsed: item.value(forAttribute: "kMDItemLastUsedDate") as? Date
                ))
            }
            return candidates
        }
    }
}
