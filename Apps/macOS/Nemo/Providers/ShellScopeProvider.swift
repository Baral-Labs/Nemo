import AppKit
import SwiftUI
import NemoCore

/// `sh` (or `>` from the root): runs a shell command without opening a terminal. ↵ runs it and
/// shows the output beside the list; history rows re-run earlier commands.
@MainActor
final class ShellScopeProvider: ScopeProvider {
    let scope = SearchScope.shell
    private let runner = ShellRunner()
    private var commands: [String: String] = [:]

    func search(_ query: String) async -> [ResultSection] {
        commands = [:]
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        var sections: [ResultSection] = []
        if !trimmed.isEmpty {
            sections.append(ResultSection("Command", items: [item(for: trimmed, key: "shell:run", title: "Run “\(trimmed)”", subtitle: ShellRunner.shellPath)]))
        }
        let history = Preferences.shellHistory.matching(trimmed).filter { $0 != trimmed }
        if !history.isEmpty {
            sections.append(ResultSection("History", items: history.map { item(for: $0, key: "shell:history:\($0)", title: $0, subtitle: nil) }))
        }
        return sections
    }

    private func item(for command: String, key: String, title: String, subtitle: String?) -> SearchItem {
        commands[key] = command
        return SearchItem(stableKey: key, title: title, subtitle: subtitle, subtype: .systemCommand,
                          target: .command(id: key), symbolName: key == "shell:run" ? "apple.terminal" : "clock.arrow.circlepath")
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        commands[item.stableKey] == nil ? nil : "Run Command"
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        guard let command = commands[item.stableKey] else { return false }
        run(command, context: context)
        return true
    }

    private func run(_ command: String, context: ScopeActionContext) {
        var history = Preferences.shellHistory
        history.record(command)
        Preferences.shellHistory = history
        runner.run(command, timeout: Preferences.shellTimeoutSeconds)
        context.refresh()
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        guard let command = commands[item.stableKey] else { return nil }
        return AnyView(ShellOutputView(runner: runner, command: command))
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let command = commands[item.stableKey] else { return [] }
        var actions: [LauncherAction] = []
        if runner.command == command, !runner.output.text.isEmpty {
            actions.append(LauncherAction(id: "copyOutput", title: "Copy Output", symbol: "doc.on.doc", shortcut: "⇧⌘C") { [runner] in
                context.copyWithHUD(runner.output.text)
            })
        }
        if runner.isRunning {
            actions.append(LauncherAction(id: "stop", title: "Stop", symbol: "stop.fill", shortcut: "⌃C") { [runner] in
                runner.stop()
            })
        }
        actions.append(LauncherAction(id: "runInTerminal", title: "Run in \(TerminalLauncher.preferred.bundleID == "com.googlecode.iterm2" ? "iTerm" : "Terminal")",
                                      symbol: "terminal", shortcut: "⌘T") {
            context.close()
            TerminalLauncher.run(command: command)
        })
        actions.append(LauncherAction(id: "copyCommand", title: "Copy Command", symbol: "chevron.left.forwardslash.chevron.right", shortcut: "⌥⌘C") {
            context.copyWithHUD(command)
        })
        if Preferences.shellHistory.commands.contains(command) {
            actions.append(LauncherAction(id: "removeHistory", title: "Remove from History", symbol: "trash", shortcut: "⌃X") {
                var history = Preferences.shellHistory
                history.remove(command)
                Preferences.shellHistory = history
                context.refresh()
            })
        }
        return actions
    }
}

private struct ShellOutputView: View {
    let runner: ShellRunner
    let command: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("$ \(command)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                if isCurrent { status }
            }
            Divider()
            if isCurrent {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if runner.output.isTruncated {
                                Text("… earlier output truncated")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(runner.output.text.isEmpty && !runner.isRunning ? "No output" : runner.output.text)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(runner.output.text.isEmpty ? .tertiary : .primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 1).id("end")
                        }
                    }
                    .onChange(of: runner.output.text.count) { proxy.scrollTo("end", anchor: .bottom) }
                }
            } else {
                Spacer()
                Text("Press ↵ to run in \((ShellRunner.shellPath as NSString).lastPathComponent)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(14)
    }

    private var isCurrent: Bool { runner.command == command }

    @ViewBuilder private var status: some View {
        if runner.isRunning {
            ProgressView().controlSize(.small)
        } else if runner.timedOut {
            Label("Timed out", systemImage: "clock.badge.exclamationmark").foregroundStyle(.orange).font(.system(size: 11))
        } else if let code = runner.exitCode {
            let time = runner.duration.map { String(format: " · %.1fs", $0) } ?? ""
            Text(code == 0 ? "Done\(time)" : "Exit \(code)\(time)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(code == 0 ? Color.green : Color.red)
        }
    }
}
