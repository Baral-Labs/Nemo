import AppKit
import KeyboardShortcuts
import NemoAI
import NemoCore
import SwiftUI

/// Settings › AI › Commands: turn built-ins on or off, and add, edit, duplicate or delete your own.
struct AICommandsSection: View {
    let settings: AISettings
    @State private var selection: String?

    private var configuration: AIConfiguration { settings.configuration }
    private var rows: [AICommand] { AICommand.builtIns + configuration.commands }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Commands")
                    Spacer()
                    Button("New Command") { add(AICommand(name: "New Command", keyword: "", prompt: "{selection}")) }
                        .controlSize(.small)
                    Button("Duplicate") { if let command = selected { add(command.duplicate()) } }
                        .controlSize(.small)
                        .disabled(selected == nil)
                    Button("Delete", action: deleteSelected)
                        .controlSize(.small)
                        .disabled(selected?.isBuiltIn != false)
                }
                List(rows, selection: $selection) { command in
                    CommandRow(command: command, isEnabled: enabledBinding(command))
                }
                .frame(height: 200)
            }
        } header: {
            Text("AI Commands")
        } footer: {
            SettingsFooter("Commands appear in the launcher's root search. Select text in any app, open Nemo and run one — or give it a global hotkey to run it without opening the launcher.")
        }
        if let id = selection {
            if let index = configuration.commands.firstIndex(where: { $0.id == id }) {
                CommandEditor(command: Binding(get: { settings.configuration.commands[index] },
                                               set: { settings.configuration.commands[index] = $0 }),
                              settings: settings)
                    .id(id)
            } else if let builtIn = AICommand.builtIns.first(where: { $0.id == id }) {
                BuiltInCommandView(command: builtIn) { add(builtIn.duplicate()) }
                    .id(id)
            }
        }
    }

    private var selected: AICommand? { rows.first { $0.id == selection } }

    private func enabledBinding(_ command: AICommand) -> Binding<Bool>? {
        guard command.isBuiltIn else { return nil }
        return Binding {
            !settings.configuration.disabledBuiltIns.contains(command.id)
        } set: { enabled in
            if enabled {
                settings.configuration.disabledBuiltIns.remove(command.id)
            } else {
                settings.configuration.disabledBuiltIns.insert(command.id)
            }
        }
    }

    private func add(_ command: AICommand) {
        settings.configuration.commands.append(command)
        selection = command.id
    }

    private func deleteSelected() {
        guard let command = selected, !command.isBuiltIn else { return }
        AICommandHotkey.remove(command)
        settings.configuration.commands.removeAll { $0.id == command.id }
        selection = nil
    }
}

private struct CommandRow: View {
    let command: AICommand
    let isEnabled: Binding<Bool>?

    var body: some View {
        HStack {
            Image(systemName: command.symbolName)
                .frame(width: 20)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(command.name.isEmpty ? "Untitled" : command.name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let isEnabled {
                Toggle("Enabled", isOn: isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        }
        .tag(command.id)
    }

    private var detail: String {
        let source = command.isBuiltIn ? "Built-in" : "Custom"
        return "\(source) · \(command.output.displayName)"
    }
}

// MARK: - Built-in

private struct BuiltInCommandView: View {
    let command: AICommand
    let duplicate: () -> Void

    var body: some View {
        Section {
            LabeledContent("Output", value: command.output.displayName)
            LabeledContent("Prompt") {
                Text(command.prompt)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("Hotkey") { AICommandHotkey.Recorder(command: command) }
        } header: {
            Text(command.name)
        } footer: {
            HStack {
                SettingsFooter("Built-in commands use the default model. Duplicate one to change its prompt, output or model.")
                Spacer()
                Button("Duplicate…", action: duplicate).controlSize(.small)
            }
        }
    }
}

// MARK: - Editor

private struct CommandEditor: View {
    @Binding var command: AICommand
    let settings: AISettings

    private static let symbols = [
        "sparkles", "wand.and.stars", "text.bubble", "character.book.closed", "globe", "envelope",
        "doc.text", "list.bullet", "checkmark.seal", "lightbulb", "chevron.left.forwardslash.chevron.right",
        "text.redaction", "quote.bubble", "pencil", "brain",
    ]

    var body: some View {
        Section {
            TextField("Name", text: $command.name)
            TextField("Keyword", text: $command.keyword, prompt: Text("Extra search term (optional)"))
            Picker("Icon", selection: $command.symbolName) {
                ForEach(symbolOptions, id: \.self) { symbol in
                    Label(symbol, systemImage: symbol).labelStyle(.iconOnly).tag(symbol)
                }
            }
            Picker("Output", selection: $command.output) {
                ForEach(AICommand.Output.allCases, id: \.self) { output in
                    Text(output.displayName).tag(output)
                }
            }
            Picker("Model", selection: $command.model) {
                Text("Default model").tag(String?.none)
                ForEach(settings.configuration.providers) { provider in
                    Section(provider.name) {
                        ForEach(provider.models, id: \.self) { model in
                            Text(model).tag(String?.some(AIModelRef(providerID: provider.id, modelID: model).storageKey))
                        }
                    }
                }
            }
            Toggle("Only run on this Mac", isOn: $command.onDeviceOnly)
            if command.onDeviceOnly, let problem = onDeviceProblem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            LabeledContent("Hotkey") { AICommandHotkey.Recorder(command: command) }
        } header: {
            Text(command.name.isEmpty ? "Command" : command.name)
        } footer: {
            SettingsFooter("“Only run on this Mac” refuses to send the prompt anywhere except Apple Intelligence or a model server on localhost, such as Ollama or LM Studio.")
        }
        Section {
            TextEditor(text: $command.prompt)
                .font(.body.monospaced())
                .frame(minHeight: 110)
                .scrollContentBackground(.hidden)
            HStack(spacing: 6) {
                Text("Insert:").font(.caption).foregroundStyle(.secondary)
                ForEach(insertable, id: \.self) { placeholder in
                    Button("{\(placeholder.rawValue)}") { command.prompt += "{\(placeholder.rawValue)}" }
                        .font(.caption.monospaced())
                        .controlSize(.small)
                        .help(placeholder.displayName)
                }
            }
        } header: {
            Text("Prompt")
        } footer: {
            SettingsFooter("{selection} is the text selected in the app you were using, {argument} asks for input when the command runs, {clipboard} is the clipboard's text, {browser-tab} is the frontmost browser tab, and {date} is today's date.")
        }
    }

    private var insertable: [PromptTemplate.Placeholder] { [.selection, .argument, .clipboard, .browserTab, .date] }

    private var symbolOptions: [String] {
        Self.symbols.contains(command.symbolName) ? Self.symbols : [command.symbolName] + Self.symbols
    }

    private var onDeviceProblem: String? {
        do {
            _ = try settings.configuration.resolveModel(for: command)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

// MARK: - Hotkeys

/// AI commands get global hotkeys through the same item-hotkey list as apps and scripts.
@MainActor
enum AICommandHotkey {
    static func remove(_ command: AICommand) {
        KeyboardShortcuts.reset(.item(command.commandID))
        Preferences.itemHotkeys.removeAll { $0 == command.commandID }
        NotificationCenter.default.post(name: .favoritesChanged, object: nil)
    }

    struct Recorder: View {
        let command: AICommand

        var body: some View {
            KeyboardShortcuts.Recorder(for: .item(command.commandID)) { shortcut in
                var keys = Preferences.itemHotkeys
                if shortcut == nil {
                    keys.removeAll { $0 == command.commandID }
                } else if !keys.contains(command.commandID) {
                    keys.append(command.commandID)
                }
                Preferences.itemHotkeys = keys
                (NSApp.delegate as? AppDelegate)?.itemHotkeysChanged()
                NotificationCenter.default.post(name: .favoritesChanged, object: nil)
            }
        }
    }
}
