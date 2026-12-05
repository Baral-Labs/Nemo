import NemoAgent
import NemoAI
import SwiftUI

/// Lets the user send this Mac's region settings and model with each request.
struct MacContextSection: View {
    @Bindable var settings: AISettings
    @State private var showingPreview = false

    var body: some View {
        Section {
            Toggle("Tell AI about this Mac's settings", isOn: $settings.configuration.shareMacContext)
            DisclosureGroup("What's sent", isExpanded: $showingPreview) {
                Text(PersonalContext(device: nil).promptSection)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } header: {
            Text("Personalization")
        } footer: {
            SettingsFooter("When on, every request includes your region and language, time zone, units, clock, currency, first day of the week and Mac model, so answers use your conventions. It's read fresh each time and never saved. To teach the AI lasting facts about you, use Learn About Me in Memory.")
        }
    }
}

/// Reads the sources the user picks, then lets them choose and edit which facts to save to Memory.
struct PersonalizeSheet: View {
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var selected: Set<PersonalSource> = [.account, .contactCard, .apps, .developer]
    @State private var facts: [PersonalFact] = []
    @State private var included: Set<String> = []
    @State private var failures: [PersonalSource: String] = [:]
    @State private var phase = Phase.choosing
    @State private var saveError: String?

    private enum Phase { case choosing, reading, reviewing }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Learn About Me").font(.title2.weight(.semibold))
            switch phase {
            case .choosing: chooser
            case .reading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .reviewing: review
            }
            if let saveError {
                Text(saveError).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                switch phase {
                case .choosing:
                    Button("Continue", action: read)
                        .keyboardShortcut(.defaultAction)
                        .disabled(selected.isEmpty)
                case .reading:
                    EmptyView()
                case .reviewing:
                    Button(included.isEmpty ? "Save" : "Save \(included.count) to Memory", action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(included.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pick where Nemo may look. You'll see every fact before anything is saved, and you can edit or remove them later in Memory.")
                .foregroundStyle(.secondary)
            ForEach(PersonalSource.allCases) { source in
                Toggle(isOn: Binding(get: { selected.contains(source) },
                                     set: { if $0 { selected.insert(source) } else { selected.remove(source) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.title)
                        Text(source.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            Text("Saved facts are sent to the model you chat with, as part of Memory.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var review: some View {
        List {
            ForEach(PersonalSource.allCases.filter(selected.contains)) { source in
                Section(source.title) {
                    if let failure = failures[source] {
                        Text(failure).foregroundStyle(.secondary)
                    } else if !facts.contains(where: { $0.source == source }) {
                        Text("Nothing new found.").foregroundStyle(.secondary)
                    }
                    ForEach($facts) { $fact in
                        if fact.source == source { FactRow(fact: $fact, included: $included) }
                    }
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: false))
    }

    private func read() {
        phase = .reading
        let sources = PersonalSource.allCases.filter(selected.contains)
        Task {
            var found: [PersonalFact] = []
            var failures: [PersonalSource: String] = [:]
            for source in sources {
                do {
                    found += try await PersonalizationService.facts(from: source)
                } catch {
                    failures[source] = error.localizedDescription
                }
            }
            facts = Self.newFacts(found, saved: AgentServices.memory.all())
            included = Set(facts.filter { !$0.isSensitive }.map(\.id))
            self.failures = failures
            phase = .reviewing
        }
    }

    /// `found` without duplicates or facts already in memory.
    private static func newFacts(_ found: [PersonalFact], saved: [MemoryItem]) -> [PersonalFact] {
        var seen = Set(saved.map { $0.text.lowercased() })
        return found.filter { seen.insert($0.text.lowercased()).inserted }
    }

    private func save() {
        var errors: [String] = []
        for fact in facts where included.contains(fact.id) {
            do {
                try AgentServices.memory.add(fact.text, source: .mac)
            } catch {
                errors.append("“\(fact.text)”: \(error.localizedDescription)")
            }
        }
        onSave()
        if errors.isEmpty {
            dismiss()
        } else {
            saveError = "Some facts weren't saved. " + errors.joined(separator: " ")
        }
    }
}

private struct FactRow: View {
    @Binding var fact: PersonalFact
    @Binding var included: Set<String>

    var body: some View {
        HStack {
            Toggle("", isOn: Binding(get: { included.contains(fact.id) },
                                     set: { if $0 { included.insert(fact.id) } else { included.remove(fact.id) } }))
                .labelsHidden()
            TextField("Fact", text: $fact.text)
                .labelsHidden()
                .textFieldStyle(.plain)
            if fact.isSensitive {
                Image(systemName: "lock")
                    .foregroundStyle(.secondary)
                    .help("Private detail, so it starts unticked")
            }
        }
    }
}
