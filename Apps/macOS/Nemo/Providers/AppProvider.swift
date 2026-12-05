import AppKit
import OSLog
import NemoCore

/// Discovers installed applications with Spotlight, falling back to a directory scan.
@MainActor
final class AppProvider {
    private(set) var items: [SearchItem] = []
    var onChange: (() -> Void)?

    private let query = NSMetadataQuery()
    private var observers: [NSObjectProtocol] = []
    private var scannedPaths: Set<String> = []
    private var spotlightPaths: Set<String> = []
    private var rebuildTask: Task<Void, Never>?
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "AppProvider")

    nonisolated static let searchRoots: [String] = [
        "/Applications",
        "/System/Applications",
        "/System/Library/CoreServices/Applications",
        NSHomeDirectory() + "/Applications",
    ]
    nonisolated static let extraApps: [String] = ["/System/Library/CoreServices/Finder.app"]

    func start() {
        Task {
            let paths = await Task.detached(priority: .userInitiated) { Self.scanDirectories() }.value
            scannedPaths = paths
            rebuild()
        }
        startSpotlight()
    }

    func stop() {
        query.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    private func startSpotlight() {
        query.predicate = NSPredicate(format: "kMDItemContentType == 'com.apple.application-bundle'")
        query.searchScopes = Self.searchRoots
        query.notificationBatchingInterval = 1
        let center = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(center.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.collectSpotlightResults() }
            })
        }
        if !query.start() {
            logger.warning("Spotlight query failed to start; relying on directory scan")
        }
    }

    private func collectSpotlightResults() {
        query.disableUpdates()
        defer { query.enableUpdates() }
        var paths: Set<String> = []
        for case let item as NSMetadataItem in query.results {
            if let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                paths.insert(path)
            }
        }
        // Launching an app updates its metadata (last-used date) and fires an update;
        // only rebuild when the set of apps actually changed.
        guard paths != spotlightPaths else { return }
        spotlightPaths = paths
        rebuild()
    }

    private func rebuild() {
        let paths = scannedPaths.union(spotlightPaths).union(Self.extraApps)
        rebuildTask?.cancel()
        rebuildTask = Task {
            let built = await Task.detached(priority: .userInitiated) { Self.buildItems(paths: paths) }.value
            guard !Task.isCancelled else { return }
            items = built
            logger.info("Indexed \(built.count) applications")
            onChange?()
        }
    }

    // MARK: Background work

    nonisolated private static func scanDirectories() -> Set<String> {
        let fm = FileManager.default
        var result: Set<String> = []
        func visit(_ dir: String, depth: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names where !name.hasPrefix(".") {
                let path = (dir as NSString).appendingPathComponent(name)
                if name.hasSuffix(".app") {
                    result.insert(path)
                } else if depth > 0 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                        visit(path, depth: depth - 1)
                    }
                }
            }
        }
        for root in searchRoots { visit(root, depth: 2) }
        return result
    }

    nonisolated private static func buildItems(paths: Set<String>) -> [SearchItem] {
        let fm = FileManager.default
        var items: [SearchItem] = []
        // Symlinked apps (e.g. /Applications/Utilities/Feedback Assistant.app) resolve to one entry.
        let resolved = Set(paths.map { ($0 as NSString).resolvingSymlinksInPath })
        for path in resolved.sorted() {
            // Skip helper apps nested inside other bundles.
            if path.dropLast().contains(".app/") { continue }
            guard fm.fileExists(atPath: path) else { continue }
            let bundle = Bundle(path: path)
            let info = bundle?.infoDictionary ?? [:]
            if (info["LSBackgroundOnly"] as? Bool) == true || (info["LSBackgroundOnly"] as? String) == "1" { continue }

            let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let displayName = (fm.displayName(atPath: path) as NSString).deletingPathExtension
            let title = displayName.isEmpty ? fileName : displayName
            var alternates: [String] = [fileName]
            let localized = bundle?.localizedInfoDictionary
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let name = localized?[key] as? String { alternates.append(name) }
                if let name = info[key] as? String { alternates.append(name) }
            }
            var seen: Set<String> = [title.lowercased()]
            alternates = alternates.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }

            items.append(SearchItem(
                stableKey: "app:\(path)",
                title: title,
                subtype: .app,
                alternateNames: alternates,
                keywords: Self.bundleKeyword(bundle?.bundleIdentifier, seen: seen),
                target: .application(path: path)
            ))
        }

        // Disambiguate duplicate titles with their parent directory.
        let counts = Dictionary(grouping: items, by: { $0.title.lowercased() }).mapValues(\.count)
        for index in items.indices where counts[items[index].title.lowercased(), default: 0] > 1 {
            if case .application(let path) = items[index].target {
                items[index].subtitle = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            }
        }
        // Different apps can share both a display name and a folder (Siri and Siri AI), so add the file name.
        let subtitleCounts = Dictionary(grouping: items.filter { $0.subtitle != nil }, by: { "\($0.title.lowercased())|\($0.subtitle ?? "")" }).mapValues(\.count)
        for index in items.indices {
            guard let subtitle = items[index].subtitle,
                  subtitleCounts["\(items[index].title.lowercased())|\(subtitle)", default: 0] > 1,
                  case .application(let path) = items[index].target else { continue }
            items[index].subtitle = subtitle + "/" + (path as NSString).lastPathComponent
        }
        return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Only the last bundle-ID component is searchable. Matching the full ID made
    /// "saf" hit every Safari web app (`com.apple.Safari.WebApp.*`).
    nonisolated private static func bundleKeyword(_ identifier: String?, seen: Set<String>) -> [String] {
        guard let last = identifier?.split(separator: ".").last.map(String.init),
              last.count > 2, !seen.contains(last.lowercased()) else { return [] }
        return [last]
    }
}
