import AppKit
import SwiftUI
import NemoCore

/// `ps`: listening TCP ports and running processes. ↵ quits the process (after confirming),
/// ⇧⌘⌫ force-kills it. Type a port number (`3000` or `:3000`) to find what's listening on it.
@MainActor
final class ProcessScopeProvider: ScopeProvider {
    let scope = SearchScope.processes

    private struct Snapshot {
        var processes: [ProcessInfoRow]
        var ports: [ListeningPort]
        var taken: Date
    }

    private struct Target {
        let pid: Int32
        let name: String
        let path: String?
    }

    private var snapshot: Snapshot?
    private var targets: [String: Target] = [:]
    private static let snapshotLifetime: TimeInterval = 3
    private static let processLimit = 60

    func search(_ query: String) async -> [ResultSection] {
        let current: Snapshot
        if let snapshot, Date().timeIntervalSince(snapshot.taken) < Self.snapshotLifetime {
            current = snapshot
        } else {
            let (processes, ports) = await Task.detached(priority: .userInitiated) { Self.collect() }.value
            current = Snapshot(processes: processes, ports: ports, taken: Date())
            snapshot = current
        }
        targets = [:]

        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        let paths = Dictionary(current.processes.map { ($0.pid, $0.command) }, uniquingKeysWith: { first, _ in first })
        var sections: [ResultSection] = []

        let ports: [ListeningPort]
        if let port = ProcessListing.portQuery(trimmed) {
            ports = current.ports.filter { String($0.port).hasPrefix(String(port)) }
        } else if trimmed.isEmpty {
            ports = current.ports
        } else {
            ports = current.ports.filter { $0.command.lowercased().contains(trimmed) }
        }
        if !ports.isEmpty {
            sections.append(ResultSection("Listening Ports", items: ports.map { port in
                let key = "port:\(port.pid):\(port.port)"
                let path = paths[port.pid]
                targets[key] = Target(pid: port.pid, name: path.map { ($0 as NSString).lastPathComponent } ?? port.command, path: path)
                return SearchItem(
                    stableKey: key,
                    title: ":\(port.port)  \(targets[key]!.name)",
                    subtitle: "PID \(port.pid) · \(port.address)",
                    subtype: .systemCommand,
                    target: iconTarget(pid: port.pid, key: key),
                    symbolName: appBundlePath(pid: port.pid) == nil ? "network" : nil
                )
            }))
        }

        if ProcessListing.portQuery(trimmed) == nil {
            let matching = current.processes
                .filter { trimmed.isEmpty || $0.name.lowercased().contains(trimmed) || String($0.pid) == trimmed }
                .sorted { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.rssKB > $1.rssKB }
                .prefix(Self.processLimit)
            if !matching.isEmpty {
                sections.append(ResultSection("Processes", items: matching.map { process in
                    let key = "proc:\(process.pid)"
                    targets[key] = Target(pid: process.pid, name: process.name, path: process.command)
                    return SearchItem(
                        stableKey: key,
                        title: process.name,
                        subtitle: "PID \(process.pid) · \(String(format: "%.1f", process.cpu))% CPU · \(ProcessListing.formatMemory(kilobytes: process.rssKB))",
                        subtype: .systemCommand,
                        target: iconTarget(pid: process.pid, key: key),
                        symbolName: appBundlePath(pid: process.pid) == nil ? "gearshape" : nil
                    )
                }))
            }
        }
        return sections
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        targets[item.stableKey] == nil ? nil : "Quit Process"
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        guard let target = targets[item.stableKey] else { return false }
        terminate(target, force: false, context: context)
        return true
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let target = targets[item.stableKey] else { return [] }
        var actions = [
            LauncherAction(id: "forceKill", title: "Force Kill", symbol: "xmark.octagon", shortcut: "⇧⌘⌫") { [weak self] in
                self?.terminate(target, force: true, context: context)
            },
            LauncherAction(id: "copyPID", title: "Copy PID", symbol: "number", shortcut: "⇧⌘C") {
                context.copyWithHUD(String(target.pid))
            },
        ]
        if let path = target.path, path.hasPrefix("/") {
            actions.append(LauncherAction(id: "revealProcess", title: "Show in Finder", symbol: "folder", shortcut: "⌘O") {
                context.close()
                NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
            })
        }
        return actions
    }

    private func terminate(_ target: Target, force: Bool, context: ScopeActionContext) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = force ? "Force kill \(target.name)?" : "Quit \(target.name)?"
        alert.informativeText = force
            ? "PID \(target.pid) will be stopped immediately. Unsaved work will be lost."
            : "PID \(target.pid) will be asked to quit."
        alert.alertStyle = .warning
        alert.addButton(withTitle: force ? "Force Kill" : "Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        snapshot = nil
        context.close()
        if kill(target.pid, force ? SIGKILL : SIGTERM) == 0 {
            HUD.show(force ? "Killed \(target.name)" : "Quit \(target.name)")
        } else {
            let reason = errno == EPERM ? "Permission denied" : String(cString: strerror(errno))
            HUD.show("Couldn't stop \(target.name): \(reason)", symbol: "exclamationmark.triangle.fill", duration: 2.5)
        }
    }

    private func appBundlePath(pid: Int32) -> String? {
        NSRunningApplication(processIdentifier: pid)?.bundleURL?.path(percentEncoded: false)
    }

    /// App processes get the app's icon via the default `.application` icon path; activation is handled here.
    private func iconTarget(pid: Int32, key: String) -> SearchTarget {
        appBundlePath(pid: pid).map { .application(path: $0) } ?? .command(id: key)
    }

    private nonisolated static func collect() -> ([ProcessInfoRow], [ListeningPort]) {
        let ps = (try? ProcessRunner.run("/bin/ps", ["-axo", "pid=,pcpu=,rss=,comm="], timeout: 5))?.stdout ?? ""
        let lsof = (try? ProcessRunner.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"], timeout: 5))?.stdout ?? ""
        let own = ProcessInfo.processInfo.processIdentifier
        return (ProcessListing.parsePS(ps).filter { $0.pid != own }, ProcessListing.parseLsof(lsof))
    }
}
