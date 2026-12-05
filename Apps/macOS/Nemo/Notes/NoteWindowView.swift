import SwiftUI
import NemoCore

/// The floating note: a Markdown text editor with an edit/preview toggle, plus New, Copy and Delete.
struct NoteWindowView: View {
    @Bindable var model: NoteEditorModel
    var onNew: () -> Void
    var onDelete: () -> Void
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 320, minHeight: 240)
        .onAppear { editorFocused = true }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(model.title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Picker("Mode", selection: $model.isPreview) {
                Text("Edit").tag(false)
                Text("Preview").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 130)
            .help("Switch between editing and preview (⌘E)")
            Button(action: onNew) { Image(systemName: "square.and.pencil") }
                .help("New Note (⌘N)")
                .keyboardShortcut("n", modifiers: .command)
            Button { copyMarkdown() } label: { Image(systemName: "doc.on.doc") }
                .help("Copy as Markdown (⇧⌘C)")
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!model.hasContent)
            Button(role: .destructive, action: confirmDelete) { Image(systemName: "trash") }
                .help("Delete Note (⌘⌫)")
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!model.hasContent)
            Button("") { model.isPreview.toggle() }
                .keyboardShortcut("e", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        if model.isPreview {
            ScrollView {
                if model.text.isBlank {
                    Text("Nothing to preview").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    MarkdownView(text: model.text)
                }
            }
            .contentMargins(12)
        } else {
            TextEditor(text: $model.text)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .focused($editorFocused)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            switch model.saveState {
            case .saved: Text("Saved")
            case .pending: Text("Saving…")
            case .failed: Text("Couldn't save").foregroundStyle(.red)
            }
            Spacer()
            Text("\(model.characterCount) characters")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    private func copyMarkdown() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.text, forType: .string)
    }

    private func confirmDelete() {
        let alert = NSAlert()
        alert.messageText = "Delete this note?"
        alert.informativeText = "“\(model.title)” will be deleted. This can't be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { onDelete() }
    }
}
