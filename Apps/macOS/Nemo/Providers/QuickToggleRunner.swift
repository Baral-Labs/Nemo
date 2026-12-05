import AppKit
import OSLog
import NemoCore

/// Wi-Fi, Bluetooth, Finder hidden files and Do Not Disturb toggles. Each runs off the main thread
/// and reports the new state in a HUD.
@MainActor
enum QuickToggleRunner {
    nonisolated private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "QuickToggle")

    private struct Outcome: Sendable {
        let message: String
        let symbol: String
        var failed = false
    }

    static func run(_ command: SystemCommand) {
        let focusShortcut = Preferences.focusShortcutName
        Task {
            let outcome: Outcome = await Task.detached(priority: .userInitiated) {
                switch command {
                case .toggleWiFi: toggleWiFi()
                case .toggleBluetooth: toggleBluetooth()
                case .toggleHiddenFiles: toggleHiddenFiles()
                case .toggleFocus: toggleFocus(shortcut: focusShortcut)
                default: Outcome(message: "Unsupported toggle", symbol: "exclamationmark.triangle.fill", failed: true)
                }
            }.value
            if command == .toggleFocus, outcome.failed {
                explainFocusSetup(shortcut: focusShortcut)
            } else {
                HUD.show(outcome.message, symbol: outcome.symbol, duration: outcome.failed ? 2.5 : 1.6)
            }
        }
    }

    // MARK: Wi-Fi

    nonisolated private static func toggleWiFi() -> Outcome {
        let networksetup = "/usr/sbin/networksetup"
        guard let ports = try? ProcessRunner.run(networksetup, ["-listallhardwareports"], timeout: 5),
              let device = NetworkSetupOutput.wifiDevice(fromHardwarePorts: ports.stdout),
              let power = try? ProcessRunner.run(networksetup, ["-getairportpower", device], timeout: 5),
              let isOn = NetworkSetupOutput.isPowerOn(power.stdout)
        else { return failure("No Wi-Fi interface found") }
        guard let result = try? ProcessRunner.run(networksetup, ["-setairportpower", device, isOn ? "off" : "on"], timeout: 10),
              result.exitCode == 0
        else { return failure("Couldn't change Wi-Fi") }
        return Outcome(message: isOn ? "Wi-Fi Off" : "Wi-Fi On", symbol: isOn ? "wifi.slash" : "wifi")
    }

    // MARK: Bluetooth

    nonisolated private static func toggleBluetooth() -> Outcome {
        if let blueutil = ["/opt/homebrew/bin/blueutil", "/usr/local/bin/blueutil"].first(where: FileManager.default.isExecutableFile(atPath:)),
           let state = try? ProcessRunner.run(blueutil, ["-p"], timeout: 5), state.exitCode == 0 {
            let isOn = state.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
            guard let result = try? ProcessRunner.run(blueutil, ["-p", isOn ? "0" : "1"], timeout: 10), result.exitCode == 0 else {
                return failure("Couldn't change Bluetooth")
            }
            return bluetoothOutcome(nowOn: !isOn)
        }

        typealias GetPower = @convention(c) () -> Int32
        typealias SetPower = @convention(c) (Int32) -> Void
        guard let handle = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY),
              let get = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState"),
              let set = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState")
        else { return failure("Bluetooth control unavailable — install blueutil") }
        let isOn = unsafeBitCast(get, to: GetPower.self)() != 0
        unsafeBitCast(set, to: SetPower.self)(isOn ? 0 : 1)
        Thread.sleep(forTimeInterval: 0.6)
        let nowOn = unsafeBitCast(get, to: GetPower.self)() != 0
        guard nowOn != isOn else { return failure("Couldn't change Bluetooth — try installing blueutil") }
        return bluetoothOutcome(nowOn: nowOn)
    }

    nonisolated private static func bluetoothOutcome(nowOn: Bool) -> Outcome {
        Outcome(message: nowOn ? "Bluetooth On" : "Bluetooth Off", symbol: nowOn ? "dot.radiowaves.left.and.right" : "xmark.circle")
    }

    // MARK: Finder hidden files

    nonisolated private static func toggleHiddenFiles() -> Outcome {
        let defaults = "/usr/bin/defaults"
        let current = (try? ProcessRunner.run(defaults, ["read", "com.apple.finder", "AppleShowAllFiles"], timeout: 5))?.stdout ?? ""
        let showing = FinderDefaults.showsHiddenFiles(current)
        guard let result = try? ProcessRunner.run(defaults, ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", showing ? "false" : "true"], timeout: 5),
              result.exitCode == 0
        else { return failure("Couldn't change Finder settings") }
        _ = try? ProcessRunner.run("/usr/bin/killall", ["Finder"], timeout: 5)
        return Outcome(message: showing ? "Hidden Files Hidden" : "Hidden Files Shown", symbol: showing ? "eye.slash" : "eye")
    }

    // MARK: Focus

    /// macOS has no public Focus API, so this runs a user-made Shortcut.
    nonisolated private static func toggleFocus(shortcut: String) -> Outcome {
        guard let result = try? ProcessRunner.run("/usr/bin/shortcuts", ["run", shortcut], timeout: 15), result.exitCode == 0 else {
            logger.warning("Focus shortcut \(shortcut, privacy: .public) failed")
            return failure("Focus shortcut missing")
        }
        return Outcome(message: "Do Not Disturb Toggled", symbol: "moon.fill")
    }

    private static func explainFocusSetup(shortcut: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Create the “\(shortcut)” Shortcut"
        alert.informativeText = """
            macOS doesn't let apps change Focus directly, so Nemo runs a Shortcut for it.

            In Shortcuts, create a shortcut named “\(shortcut)” with the action “Set Focus” → Do Not Disturb → Toggle. \
            You can change the name in Settings › General.
            """
        alert.addButton(withTitle: "Open Shortcuts")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    nonisolated private static func failure(_ message: String) -> Outcome {
        logger.error("\(message, privacy: .public)")
        return Outcome(message: message, symbol: "exclamationmark.triangle.fill", failed: true)
    }
}
