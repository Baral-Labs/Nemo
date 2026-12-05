import Foundation

/// What to do to bring the index in line with the folder.
public struct ScreenshotIndexPlan: Equatable, Sendable {
    /// New or changed images that need OCR, newest first so the latest screenshots become searchable first.
    public var toIndex: [ScreenshotFile] = []
    /// Indexed paths whose file is gone.
    public var toRemove: [String] = []
    /// Files moved or renamed without changing, so their text can be kept.
    public var renames: [Rename] = []

    public struct Rename: Equatable, Sendable {
        public let from: String
        public let to: String
    }

    public var isEmpty: Bool { toIndex.isEmpty && toRemove.isEmpty && renames.isEmpty }
}

public enum ScreenshotDiff {
    /// Compares what the index knows (`indexed`) with what is in the folder now (`onDisk`).
    /// A file at a new path with the same size and modification date as a vanished one counts as a rename.
    public static func plan(indexed: [ScreenshotFile], onDisk: [ScreenshotFile]) -> ScreenshotIndexPlan {
        let indexedByPath = Dictionary(indexed.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let diskPaths = Set(onDisk.map(\.path))
        var plan = ScreenshotIndexPlan()

        var added: [ScreenshotFile] = []
        for file in onDisk {
            if let known = indexedByPath[file.path] {
                if !known.sameVersion(as: file) { plan.toIndex.append(file) }
            } else {
                added.append(file)
            }
        }

        var vanished = indexed.filter { !diskPaths.contains($0.path) }.sorted { $0.path < $1.path }
        for file in added.sorted(by: { $0.path < $1.path }) {
            if let match = vanished.firstIndex(where: { $0.sameVersion(as: file) }) {
                plan.renames.append(.init(from: vanished.remove(at: match).path, to: file.path))
            } else {
                plan.toIndex.append(file)
            }
        }
        plan.toRemove = vanished.map(\.path)
        plan.toIndex.sort { $0.modified != $1.modified ? $0.modified > $1.modified : $0.path < $1.path }
        return plan
    }
}
