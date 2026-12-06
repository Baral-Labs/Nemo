import AppKit
import NemoHermes
import SwiftUI

struct HermesChatView: View {
    @Bindable var coordinator: HermesChatCoordinator
    @State private var renaming: HermesSidebarSession?
    @State private var deleting: HermesSidebarSession?
    @State private var renameText = ""
    @FocusState private var searchFocused: Bool

    private var groups: [HermesSidebarModel.Group] {
        var rows = coordinator.remote.sessions
        if let key = coordinator.selectedKey, let profile = coordinator.selectedProfile,
           !rows.contains(where: { $0["id"].text == key && ($0["_nemo_profile"].text ?? $0["profile"].text ?? coordinator.remote.defaultProfile) == profile }) {
            rows.insert(.object(["id": .string(key), "_nemo_profile": .string(profile),
                                 "title": .string(coordinator.remote.reducer?.title ?? "New Session")]), at: 0)
        }
        return HermesSidebarModel.groups(rows: rows, projects: coordinator.remote.projects,
                                  defaultProfile: coordinator.remote.defaultProfile, search: coordinator.search)
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
            TextField("Search Sessions", text: $coordinator.search)
                .textFieldStyle(.roundedBorder).focused($searchFocused).padding(10)
            List(selection: Binding(get: { coordinator.selectedID }, set: { coordinator.select($0) })) {
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.sessions) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title).lineLimit(1)
                                if let date = row.updated {
                                    Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .tag(row.id)
                            .contextMenu {
                                Button("Rename…") { renaming = row; renameText = row.title }
                                Button("Delete…", role: .destructive) { deleting = row }
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if groups.isEmpty {
                    Text(coordinator.search.isEmpty ? "No sessions yet" : "No matches")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
            .toolbar {
                ToolbarItem {
                    Button("New Session", systemImage: "square.and.pencil") { coordinator.newSession() }
                        .keyboardShortcut("n", modifiers: .command)
                        .help("New Session (⌘N)")
                        .disabled(coordinator.busy)
                }
                ToolbarItem {
                    Button("Search Sessions", systemImage: "magnifyingglass") { searchFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                }
            }
        } detail: {
            HermesChatDetail(coordinator: coordinator)
        }
        .alert("Rename Session", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Rename") { if let renaming { coordinator.rename(renaming, title: renameText) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Delete Session?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let deleting { coordinator.delete(deleting) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("This deletes the session from the Hermes server.") }
    }
}

private struct HermesChatDetail: View {
    @Bindable var coordinator: HermesChatCoordinator
    @FocusState private var focused: Bool
    private var remote: HermesSessionController { coordinator.remote }
    private var running: Bool { remote.reducer?.isRunning == true }
    private var items: [HermesTranscriptEvent] {
        HermesHistoryProjection.items(remote.history, live: remote.displayItems, snapshot: remote.snapshot,
                                      inFlightUserID: remote.initialInFlightUserID)
    }
    private var canSend: Bool { coordinator.selectedID != nil && remote.state == .connected && !coordinator.busy }

    var body: some View {
        VStack(spacing: 0) {
            if let error = coordinator.error ?? remote.lastError.map(HermesChatError.message) ?? remote.historyError.map(HermesChatError.message) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            if coordinator.selectedID == nil {
                ContentUnavailableView("Select a Session", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Choose a session or start a new one."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if coordinator.busy && items.isEmpty {
                ProgressView("Opening Session…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HermesTranscript(items: items, running: running, generatingTool: remote.reducer?.generatingTool == true,
                                 hasPendingRequest: !remote.serverRequests.isEmpty || remote.items.contains { item in
                                     switch item.kind {
                                     case .approval(let request), .clarify(let request): return !request.settled
                                     default: return false
                                     }
                                 })
                    .id(coordinator.selectedID)
            }
            composer
        }
        .navigationTitle(remote.reducer?.title ?? "Hermes")
        .toolbar {
            if running {
                ToolbarItem(placement: .primaryAction) {
                    Button("Stop", systemImage: "stop.circle") { coordinator.stop() }
                        .keyboardShortcut(".", modifiers: .command)
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: coordinator.selectedID) { focused = true }
    }

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let hasText = !coordinator.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            ChatInput(text: $coordinator.draft, focused: $focused, placeholder: running ? "Steer the current reply" : "Ask anything",
                      canSend: canSend && hasText, send: { coordinator.send(steer: running) },
                      cancelEdit: running ? { coordinator.stop() } : nil)
            HStack {
                if running {
                    Button("Steer") { coordinator.send(steer: true) }
                        .disabled(!canSend || !hasText)
                        .help("Send a direction to the running session (↵)")
                }
                Spacer()
                if running {
                    Button(action: coordinator.stop) {
                        Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white).frame(width: 24, height: 24).background(Color.accentColor, in: Circle())
                    }.buttonStyle(.plain).help("Stop (⌘. or Esc)")
                } else {
                    Button { coordinator.send() } label: {
                        Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(canSend && hasText ? Color.white : Color.secondary)
                            .frame(width: 24, height: 24)
                            .background(canSend && hasText ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Circle())
                    }.buttonStyle(.plain).disabled(!canSend || !hasText).help("Send (↵) · New line (⇧↵)")
                }
            }
            .font(.system(size: 13))
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
        .background(.background.opacity(0.7), in: shape)
        .overlay { shape.strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor), lineWidth: focused ? 1.5 : 1) }
        .contentShape(shape).onTapGesture { focused = true }
        .frame(maxWidth: 760).padding(.horizontal, 24).padding(.bottom, 16).padding(.top, 8)
        .frame(maxWidth: .infinity)
    }
}

private struct HermesTranscriptGroup: Identifiable {
    let items: [HermesTranscriptEvent]
    var id: String { items[0].id }
    static func make(_ items: [HermesTranscriptEvent]) -> [Self] {
        var groups: [Self] = []
        for item in items {
            if case .tool = item.kind, let last = groups.last, case .tool = last.items[0].kind {
                groups[groups.count - 1] = Self(items: last.items + [item])
            } else { groups.append(Self(items: [item])) }
        }
        return groups
    }
}

private struct HermesTranscript: View {
    let items: [HermesTranscriptEvent]
    let running: Bool
    let generatingTool: Bool
    let hasPendingRequest: Bool
    @State private var following = true
    @State private var nearBottom = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(HermesTranscriptGroup.make(items)) { group in
                        if case .tool = group.items[0].kind {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(group.items) { item in
                                    if case .tool(let tool) = item.kind { HermesToolRow(tool: tool) }
                                }
                            }
                        } else { row(group.items[0]) }
                    }
                    if hasPendingRequest {
                        Label("Waiting for a response on the Hermes server", systemImage: "hand.raised")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if running && (generatingTool || !hasLiveActivity) {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text(generatingTool ? "Preparing tool…" : "Working…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .font(.system(size: 13.5)).frame(maxWidth: 760)
                .padding(.horizontal, 24).padding(.vertical, 20).frame(maxWidth: .infinity)
                .background(HermesScrollObserver { distance, user in
                    nearBottom = HermesScrollPolicy.nearBottom(distance: distance)
                    following = HermesScrollPolicy.following(current: following, distance: distance, userScrolled: user)
                })
            }
            .overlay(alignment: .bottom) {
                if !nearBottom && !following {
                    Button("Jump to latest", systemImage: "arrow.down") {
                        following = true; nearBottom = true
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small).padding(.bottom, 10)
                }
            }
            .onChange(of: items) { if following { proxy.scrollTo("end", anchor: .bottom) } }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var hasLiveActivity: Bool {
        guard let last = items.last else { return false }
        switch last.kind {
        case .assistant(_, let streaming): return streaming
        case .reasoning: return last.endedAt == nil && last.startedAt != nil
        case .tool(let tool): return tool.state == .running
        default: return false
        }
    }

    @ViewBuilder private func row(_ item: HermesTranscriptEvent) -> some View {
        switch item.kind {
        case .user(let text):
            Text(text).textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 60)
        case .assistant(let text, _): MarkdownView(text: text)
        case .reasoning(let text): HermesThinkingRow(text: text, started: item.startedAt, ended: item.endedAt)
        case .turn(.interrupted): Label("Interrupted", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary)
        case .turn(.error(let message)):
            Label(message ?? "The reply ended with an error.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
        case .turn(.finished), .tool, .approval, .clarify: EmptyView()
        }
    }
}

private struct HermesThinkingRow: View {
    let text: String
    let started: Date?
    let ended: Date?
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(text).textSelection(.enabled).foregroundStyle(.secondary).padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                Label("Thinking", systemImage: "brain")
                if let started {
                    if let ended { Text("\(max(0, Int(ended.timeIntervalSince(started))))s") }
                    else { Text(started, style: .timer).monospacedDigit() }
                }
                if ended == nil, started != nil, !expanded {
                    Text(text.split(whereSeparator: \.isNewline).last.map(String.init) ?? text).lineLimit(1)
                }
            }.foregroundStyle(.secondary)
        }
        .font(.caption)
    }
}

private struct HermesToolRow: View {
    let tool: HermesTranscriptEvent.Tool
    @State private var expanded = false
    private var output: String? {
        if let text = tool.output.text { return text }
        guard tool.output != .null, let data = try? JSONEncoder().encode(tool.output) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { if output != nil { expanded.toggle() } } label: {
                HStack(spacing: 7) {
                    status.frame(width: 14)
                    Text(tool.name ?? "Tool").fontWeight(.medium)
                    if let args = tool.argumentsSummary { Text(args).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    Spacer(minLength: 0)
                    if output != nil { Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9)) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded, let output {
                ScrollView { Text(output).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 180)
            }
        }
        .font(.system(size: 12.5)).padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
    @ViewBuilder private var status: some View {
        switch tool.state {
        case .running: ProgressView().controlSize(.mini).help("Running")
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Succeeded")
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).help("Failed")
        case .completed: Image(systemName: "checkmark.circle").foregroundStyle(.secondary).help("Completed")
        }
    }
}

/// Observe AppKit scroll gestures separately from content reflow, so streaming cannot steal scrollback.
private struct HermesScrollObserver: NSViewRepresentable {
    let changed: (Double, Bool) -> Void
    func makeNSView(context: Context) -> ObserverView { let view = ObserverView(); view.changed = changed; return view }
    func updateNSView(_ view: ObserverView, context: Context) { view.changed = changed; view.attach() }
    static func dismantleNSView(_ view: ObserverView, coordinator: ()) { view.detach() }

    final class ObserverView: NSView {
        var changed: ((Double, Bool) -> Void)?
        weak var scroll: NSScrollView?
        var liveScroll = false
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); attach() }
        func attach() {
            guard let scroll = enclosingScrollView, self.scroll !== scroll else { return }
            detach(); self.scroll = scroll
            scroll.contentView.postsBoundsChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            center.addObserver(self, selector: #selector(started), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            center.addObserver(self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }
        func detach() { NotificationCenter.default.removeObserver(self); scroll = nil }
        @objc private func started() { liveScroll = true }
        @objc private func ended() { report(user: true); liveScroll = false }
        @objc private func boundsChanged() {
            let type = NSApp.currentEvent?.type
            let keyboardInTranscript = type == .keyDown && (window?.firstResponder as? NSView).map { view in
                scroll.map { view === $0 || view.isDescendant(of: $0) } ?? false
            } == true
            report(user: liveScroll || type == .scrollWheel || type == .leftMouseDragged || keyboardInTranscript)
        }
        private func report(user: Bool) {
            guard let scroll, let document = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            let distance = document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY
            let callback = changed
            Task { @MainActor in callback?(Double(max(0, distance)), user) }
        }
    }
}
