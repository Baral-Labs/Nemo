import AppKit
import NemoCore
import OSLog

/// Brings over data from the app's previous identity before anything else runs.
enum LegacyMigrator {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Migration")

    @MainActor
    static func run() {
        quitLegacyApp()
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: LegacyMigration.completedKey) else { return }

        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var succeeded = true
        do {
            let copied = try LegacyMigration.copySupportDirectory(
                from: applicationSupport.appending(path: AppIdentity.Legacy.name, directoryHint: .isDirectory),
                to: applicationSupport.appending(path: AppIdentity.name, directoryHint: .isDirectory)
            )
            if copied { logger.info("Copied the \(AppIdentity.Legacy.name, privacy: .public) data folder") }
        } catch {
            // Not marked complete, so it's tried again on the next launch.
            logger.error("Couldn't copy the legacy data folder: \(error.localizedDescription, privacy: .public)")
            succeeded = false
        }

        if let legacy = defaults.persistentDomain(forName: AppIdentity.Legacy.bundleIdentifier) {
            let existing = defaults.persistentDomain(forName: AppIdentity.bundleIdentifier) ?? [:]
            // The old default; someone who set up the Focus toggle has a Shortcut with this name.
            let legacyDefaults = [Preferences.Key.focusShortcutName: "\(AppIdentity.Legacy.name) Toggle Focus"]
            let imported = LegacyMigration.defaultsToImport(legacy: legacy, existing: existing, legacyDefaults: legacyDefaults)
            imported.forEach { defaults.set($0.value, forKey: $0.key) }
            logger.info("Imported \(imported.count) legacy settings")
        }

        let accounts = LegacyMigration.copyKeychainItems(
            from: Keychain(service: AppIdentity.Legacy.bundleIdentifier), to: Keychain()
        )
        if !accounts.isEmpty { logger.info("Copied \(accounts.count) Keychain items") }

        if succeeded { defaults.set(true, forKey: LegacyMigration.completedKey) }
    }

    /// Quits a running copy of the old app, which would otherwise fight over the same hotkeys.
    @MainActor
    private static func quitLegacyApp() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.Legacy.bundleIdentifier)
        guard !running.isEmpty else { return }
        logger.info("Quitting \(AppIdentity.Legacy.name, privacy: .public)")
        running.forEach { $0.terminate() }
        // Give it time to save its data before it's copied; `isTerminated` needs a run loop, so poll the pids.
        let deadline = Date.now.addingTimeInterval(5)
        while Date.now < deadline, running.contains(where: { kill($0.processIdentifier, 0) == 0 }) {
            usleep(100_000)
        }
        running.filter { kill($0.processIdentifier, 0) == 0 }.forEach { $0.forceTerminate() }
    }
}
