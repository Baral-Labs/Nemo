import Foundation
import Testing
@testable import NemoCore

@Suite struct LegacyMigrationTests {
    @Test func renamesDefaultsKeysWithTheOldName() {
        #expect(LegacyMigration.renamedDefaultsKey("NSWindow Frame SuperSpotChat") == "NSWindow Frame NemoChat")
        #expect(LegacyMigration.renamedDefaultsKey("KeyboardShortcuts_item.system:superspot-quit")
                == "KeyboardShortcuts_item.system:nemo-quit")
        #expect(LegacyMigration.renamedDefaultsKey("favorites") == "favorites")
    }

    @Test func rewritesItemKeysInNestedValuesOnly() {
        let value: [String: Any] = ["system:superspot-settings": ["system:superspot-quit", "app:com.apple.Notes"]]
        let rewritten = LegacyMigration.rewritingItemKeys(in: value) as? [String: [String]]
        #expect(rewritten == ["system:nemo-settings": ["system:nemo-quit", "app:com.apple.Notes"]])
        // A user-chosen name, such as a Shortcut's, keeps the old name.
        #expect(LegacyMigration.rewritingItemKeys(in: "SuperSpot Toggle Focus") as? String == "SuperSpot Toggle Focus")
        #expect(LegacyMigration.rewritingItemKeys(in: 42) as? Int == 42)
    }

    @Test func importsOnlyMissingDefaults() {
        let legacy: [String: Any] = [
            "showMenuBarIcon": false,
            "appearance": "dark",
            "NSWindow Frame SuperSpotSettings": "1 2 3 4",
            "favorites": ["system:superspot-settings"],
            LegacyMigration.completedKey: true,
        ]
        let imported = LegacyMigration.defaultsToImport(legacy: legacy, existing: ["appearance": "light"])
        #expect(Set(imported.keys) == ["showMenuBarIcon", "NSWindow Frame NemoSettings", "favorites"])
        #expect(imported["showMenuBarIcon"] as? Bool == false)
        #expect(imported["favorites"] as? [String] == ["system:nemo-settings"])
    }

    @Test func copiesSupportFolderOnceAndRewritesItemKeys() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LegacyMigrationTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "SuperSpot", directoryHint: .isDirectory)
        let new = root.appending(path: "Nemo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old.appending(path: "AI"), withIntermediateDirectories: true)
        try #"{"provider":"apple"}"#.write(to: old.appending(path: "AI/config.json"), atomically: true, encoding: .utf8)
        try #"{"system:superspot-quit":"q"}"#.write(to: old.appending(path: "aliases.json"), atomically: true, encoding: .utf8)

        #expect(try LegacyMigration.copySupportDirectory(from: old, to: new))
        #expect(try String(contentsOf: new.appending(path: "AI/config.json"), encoding: .utf8) == #"{"provider":"apple"}"#)
        #expect(try String(contentsOf: new.appending(path: "aliases.json"), encoding: .utf8) == #"{"system:nemo-quit":"q"}"#)
        // The original stays in place for the old app.
        #expect(FileManager.default.fileExists(atPath: old.appending(path: "AI/config.json").path(percentEncoded: false)))

        // An existing destination is never overwritten.
        try "changed".write(to: new.appending(path: "AI/config.json"), atomically: true, encoding: .utf8)
        #expect(try !LegacyMigration.copySupportDirectory(from: old, to: new))
        #expect(try String(contentsOf: new.appending(path: "AI/config.json"), encoding: .utf8) == "changed")
    }

    @Test func changedLegacyDefaultsApplyOnlyWhereUnset() {
        let legacyDefaults = ["focusShortcutName": "SuperSpot Toggle Focus"]
        let unset = LegacyMigration.defaultsToImport(legacy: [:], existing: [:], legacyDefaults: legacyDefaults)
        #expect(unset["focusShortcutName"] as? String == "SuperSpot Toggle Focus")
        let chosen = LegacyMigration.defaultsToImport(
            legacy: ["focusShortcutName": "Mine"], existing: [:], legacyDefaults: legacyDefaults)
        #expect(chosen["focusShortcutName"] as? String == "Mine")
        let current = LegacyMigration.defaultsToImport(
            legacy: [:], existing: ["focusShortcutName": "New"], legacyDefaults: legacyDefaults)
        #expect(current["focusShortcutName"] == nil)
    }

    @Test func copiesIntoEmptyDestinationAndLeavesNoStagingFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LegacyMigrationTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "SuperSpot", directoryHint: .isDirectory)
        let new = root.appending(path: "Nemo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try "x".write(to: old.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        #expect(try LegacyMigration.copySupportDirectory(from: old, to: new))
        #expect(try String(contentsOf: new.appending(path: "a.txt"), encoding: .utf8) == "x")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)).sorted() == ["Nemo", "SuperSpot"])
    }

    @Test func failedCopyLeavesNoPartialFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LegacyMigrationTests-\(UUID().uuidString)")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appending(path: "SuperSpot/locked").path(percentEncoded: false))
            try? FileManager.default.removeItem(at: root)
        }
        let old = root.appending(path: "SuperSpot", directoryHint: .isDirectory)
        let new = root.appending(path: "Nemo", directoryHint: .isDirectory)
        let locked = old.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try "x".write(to: locked.appending(path: "secret.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path(percentEncoded: false))
        #expect(throws: (any Error).self) { try LegacyMigration.copySupportDirectory(from: old, to: new) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)) == ["SuperSpot"])
    }

    @Test func missingLegacyFolderCopiesNothing() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LegacyMigrationTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try !LegacyMigration.copySupportDirectory(from: root.appending(path: "SuperSpot"), to: root.appending(path: "Nemo")))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Nemo").path(percentEncoded: false)))
    }
}
