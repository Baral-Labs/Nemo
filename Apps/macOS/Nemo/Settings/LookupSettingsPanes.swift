import KeyboardShortcuts
import NemoCore
import SwiftUI

// MARK: - Notes

struct NotesSettingsView: View {
    @AppStorage(Preferences.Key.notesEnabled) private var isEnabled = true
    @State private var noteCount: Int?

    var body: some View {
        SettingsForm(pane: .notes) {
            Section {
                Toggle("Enable Nemo Notes", isOn: $isEnabled)
                LabeledContent("Open notes") {
                    KeyboardShortcuts.Recorder(for: .scope(.notes))
                }
                LabeledContent("Notes") {
                    Text(noteCount.map { "\($0)" } ?? "—").foregroundStyle(.secondary)
                }
                LabeledContent("Folder") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppPaths.notesDirectory]) }
                }
            } header: {
                Text("Nemo Notes")
            } footer: {
                SettingsFooter("Type nn in the launcher to list or search your notes, or nn followed by text to start a new one. Notes stay on this Mac. The AI agent can search and add to them with the Nemo Notes tools; these are separate from Apple Notes.")
            }
        }
        .onAppear { noteCount = (try? NotesStorage.store?.count()) ?? nil }
        .onReceive(NotificationCenter.default.publisher(for: .notesDidChange)) { _ in
            noteCount = (try? NotesStorage.store?.count()) ?? nil
        }
    }
}

// MARK: - Screenshots

struct ScreenshotsSettingsView: View {
    @AppStorage(Preferences.Key.screenshotIndexEnabled) private var isEnabled = false
    @AppStorage(Preferences.Key.screenshotFolder) private var folderPath = ""
    @AppStorage(Preferences.Key.screenshotIndexAll) private var indexAll = false
    @State private var indexer = ScreenshotIndexer.shared
    @State private var confirmClear = false

    private var folder: URL { ScreenshotFolder.current }

    var body: some View {
        SettingsForm(pane: .screenshots) {
            Section {
                Toggle("Search screenshots by their text", isOn: $isEnabled)
                LabeledContent("Search screenshots") {
                    KeyboardShortcuts.Recorder(for: .scope(.screenshots))
                }
            } header: {
                Text("Screenshot Search")
            } footer: {
                SettingsFooter("Off by default. When on, Nemo reads the images in the folder below and recognizes the text in them on this Mac, using Apple's Vision framework, so you can find a screenshot with ss. Only the recognized text is stored, nothing leaves your Mac. macOS may ask you to allow Nemo to access the folder (for example Desktop or Documents) the first time.")
            }
            Section {
                LabeledContent("Folder") {
                    Text(folder.path(percentEncoded: false)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                LabeledContent(" ") {
                    HStack {
                        Button("Choose…", action: chooseFolder)
                        Button("Use Default") { folderPath = "" }.disabled(folderPath.isEmpty)
                    }
                }
                Toggle("Index all images in this folder", isOn: $indexAll)
            } header: {
                Text("Folder")
            } footer: {
                SettingsFooter("By default only files named like macOS screenshots (“Screenshot …”, “Screen Shot …”) are indexed. The default folder is where macOS saves screenshots, or the Desktop. Subfolders aren't searched.")
            }
            Section {
                LabeledContent("Status") {
                    Text(indexer.statusText).foregroundStyle(indexer.phase == .unreadable ? .red : .secondary)
                }
                LabeledContent("Screenshots indexed") {
                    Text("\(indexer.indexedCount)").foregroundStyle(.secondary)
                }
                LabeledContent("Last indexed") {
                    if let last = indexer.lastIndexed {
                        Text(last, format: .relative(presentation: .named)).foregroundStyle(.secondary)
                    } else {
                        Text("Never").foregroundStyle(.secondary)
                    }
                }
                LabeledContent(" ") {
                    HStack {
                        Button("Reindex") { indexer.reindex() }.disabled(!isEnabled)
                        Button("Clear Index", role: .destructive) { confirmClear = true }
                            .disabled(indexer.indexedCount == 0 && !indexer.isBusy)
                    }
                }
            } header: {
                Text("Index")
            } footer: {
                SettingsFooter("New screenshots are picked up automatically while Nemo runs. Turning the option off stops reading the folder but keeps the index until you clear it.")
            }
        }
        .confirmationDialog("Clear the screenshot index?", isPresented: $confirmClear) {
            Button("Clear Index", role: .destructive) { indexer.clearIndex() }
        } message: {
            Text("Your screenshots aren't touched. They are read again if search stays on.")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folderPath = url.path(percentEncoded: false)
    }
}

// MARK: - Dictionary

struct DictionarySettingsView: View {
    @AppStorage(Preferences.Key.dictionaryEnabled) private var isEnabled = true

    var body: some View {
        SettingsForm(pane: .dictionary) {
            Section {
                Toggle("Enable Dictionary", isOn: $isEnabled)
                LabeledContent("Look up a word") {
                    KeyboardShortcuts.Recorder(for: .scope(.dictionary))
                }
            } header: {
                Text("Dictionary")
            } footer: {
                SettingsFooter("Type def or define followed by a word in the launcher to see its definition. Lookups use the dictionaries installed in macOS, so they work offline. Add or enable more dictionaries in the Dictionary app's settings.")
            }
        }
    }
}
