import Foundation
import OSLog
import NemoCore

/// Lists System Settings panes from their ExtensionKit bundles.
@MainActor
final class SystemSettingsProvider {
    private(set) var items: [SearchItem] = []
    var onChange: (() -> Void)?

    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "SystemSettings")
    nonisolated static let extensionsDirectory = URL(filePath: "/System/Library/ExtensionKit/Extensions")

    func start() {
        Task {
            items = await Task.detached(priority: .utility) { Self.discover() }.value
            logger.info("Indexed \(self.items.count) settings panes")
            onChange?()
        }
    }

    nonisolated private static func discover() -> [SearchItem] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: extensionsDirectory, includingPropertiesForKeys: nil
        )) ?? []
        var items: [SearchItem] = []
        var seenTitles: Set<String> = []
        for url in urls where url.pathExtension == "appex" {
            guard let bundle = Bundle(url: url),
                  let bundleID = bundle.bundleIdentifier,
                  let info = bundle.infoDictionary,
                  let attributes = info["EXAppExtensionAttributes"] as? [String: Any],
                  attributes["EXExtensionPointIdentifier"] as? String == SystemSettingsCatalog.extensionPoint
            else { continue }

            let settings = attributes["SettingsExtensionAttributes"] as? [String: Any] ?? [:]
            let allowsURL = settings["allowsXAppleSystemPreferencesURLScheme"] as? Bool ?? false
            guard SystemSettingsCatalog.shouldInclude(bundleID: bundleID, allowsURLScheme: allowsURL) else { continue }

            let localized = bundle.localizedInfoDictionary
            guard let title = SystemSettingsCatalog.title(bundleID: bundleID, candidates: [
                localized?["CFBundleDisplayName"] as? String,
                localized?["CFBundleName"] as? String,
                info["CFBundleDisplayName"] as? String,
                info["CFBundleName"] as? String,
                url.deletingPathExtension().lastPathComponent,
            ]) else { continue }
            guard seenTitles.insert(title.lowercased()).inserted else { continue }

            let legacy: [String] = switch settings["legacyBundleIdentifier"] {
            case let value as String: [value]
            case let values as [String]: values
            default: []
            }
            items.append(SearchItem(
                stableKey: "settings:\(bundleID)",
                title: title,
                subtitle: "System Settings",
                subtype: .systemCommand,
                keywords: SystemSettingsCatalog.keywords(bundleID: bundleID, legacyBundleIDs: legacy),
                target: .url(SystemSettingsCatalog.url(bundleID: bundleID))
            ))
        }
        return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
