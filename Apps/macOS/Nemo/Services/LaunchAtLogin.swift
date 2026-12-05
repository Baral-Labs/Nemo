import OSLog
import ServiceManagement
import NemoCore

enum LaunchAtLogin {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "LaunchAtLogin")

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Error? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            logger.error("Launch at login change failed: \(error.localizedDescription, privacy: .public)")
            return error
        }
    }
}
