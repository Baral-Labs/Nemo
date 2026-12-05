import SwiftUI
import NemoCore

struct LauncherView: View {
    @Bindable var model: LauncherModel
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider()
            content
            Divider()
            footer
        }
        .overlay(alignment: .bottomTrailing) {
            if model.isShowingActions {
                ActionPanelView(model: model)
                    .padding(.trailing, 10)
                    .padding(.bottom, 44)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.isShowingActions)
        .background(LauncherTheme.Gloss())
        .clipShape(RoundedRectangle(cornerRadius: LauncherTheme.cornerRadius, style: .continuous))
        .tint(LauncherTheme.accent)
        .onAppear { isSearchFocused = true }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
            if let scope = model.activeScope {
                Label(scope.title, systemImage: scope.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(LauncherTheme.selection))
                    .onTapGesture { model.exitScope() }
                    .help("Esc or ⌫ to go back")
            }
            ZStack(alignment: .leading) {
                if let suffix = model.completionSuffix {
                    (Text(model.query).foregroundStyle(.clear) + Text(suffix).foregroundStyle(.tertiary))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
                TextField(model.activeScope?.placeholder ?? "Search apps, settings and commands…", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)
            }
            .font(.system(size: 20))
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
        .background(WindowDragArea())
    }

    /// Results, with the selected result's detail pane beside them when the scope provides one.
    @ViewBuilder
    private var content: some View {
        if let detail = model.selectedDetail, model.detailFillsPanel {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if let detail = model.selectedDetail {
            HStack(spacing: 0) {
                resultsList(compact: true)
                    .frame(width: 290)
                Divider()
                detail
                    .environment(\.detailFocusIndex, model.detailFocusIndex)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else if let columns = model.gridColumns {
            resultsGrid(columns: columns)
        } else {
            resultsList(compact: false)
        }
    }

    /// Square tiles per section (emoji), like Raycast's grid; arrows move by tile.
    private func resultsGrid(columns: Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.sections.isEmpty, !model.isSearching {
                        emptyState
                    }
                    let sections = model.sections
                    let starts = sections.indices.map { index in sections[..<index].reduce(0) { $0 + $1.results.count } }
                    let layout = Array(repeating: GridItem(.flexible(), spacing: 8), count: columns)
                    ForEach(Array(sections.enumerated()), id: \.offset) { sectionIndex, section in
                        sectionHeader(section.title, count: section.results.count)
                        LazyVGrid(columns: layout, spacing: 8) {
                            // Rows are keyed by position so they never move between views while results change.
                            ForEach(Array(section.results.enumerated()), id: \.offset) { index, result in
                                let resultIndex = starts[sectionIndex] + index
                                ResultTile(model: model, item: result.item, resultIndex: resultIndex)
                                    .id(LauncherModel.rowID(section: sectionIndex, index: index))
                                    .onTapGesture(count: 2) { model.selectedIndex = model.rowIndex(ofResult: resultIndex); model.activateSelection() }
                                    .onTapGesture { model.selectedIndex = model.rowIndex(ofResult: resultIndex) }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            .onChange(of: model.selectedIndex) { _, _ in
                if let id = model.selectedRowID { proxy.scrollTo(id) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func resultsList(compact: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let calculation = model.calculation {
                        sectionHeader("Calculator")
                        CalculatorCard(result: calculation, isSelected: model.isCalculationSelected)
                            .id(Self.calculatorID)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { model.selectedIndex = 0; model.activateSelection() }
                            .onTapGesture { model.selectedIndex = 0 }
                    }
                    if model.sections.isEmpty, model.calculation == nil, !model.isSearching {
                        emptyState
                    }
                    let sections = model.sections
                    let starts = sections.indices.map { index in sections[..<index].reduce(0) { $0 + $1.results.count } }
                    ForEach(Array(sections.enumerated()), id: \.offset) { sectionIndex, section in
                        sectionHeader(section.title)
                        // Rows are keyed by position, so they never move between views while results change
                        // (a moved row could keep drawing a stale highlight).
                        ForEach(Array(section.results.enumerated()), id: \.offset) { index, result in
                            let resultIndex = starts[sectionIndex] + index
                            ResultRow(model: model, item: result.item, alias: model.ranking.alias(for: result.id), resultIndex: resultIndex, compact: compact,
                                      quickKey: model.quickKey(forResult: resultIndex))
                                .id(LauncherModel.rowID(section: sectionIndex, index: index))
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { model.selectedIndex = model.rowIndex(ofResult: resultIndex); model.activateSelection() }
                                .onTapGesture { model.selectedIndex = model.rowIndex(ofResult: resultIndex) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            .onChange(of: model.selectedIndex) { _, _ in
                if model.isCalculationSelected {
                    proxy.scrollTo(Self.calculatorID)
                } else if let id = model.selectedRowID {
                    proxy.scrollTo(id)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private static let calculatorID = "calculator"

    private func sectionHeader(_ title: String, count: Int? = nil) -> some View {
        (Text(title) + Text(count.map { "  \($0)" } ?? "").foregroundStyle(.tertiary))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(emptyMessage)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }

    private var emptyMessage: String {
        if !model.query.isEmpty { return "No results" }
        if let scope = model.activeScope { return "Type to search \(scope.title.lowercased())" }
        return "Start typing to search"
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 16, height: 16)
            if model.gridColumns != nil, let item = model.selectedResult?.item {
                Text(item.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            } else if model.activeScope != nil {
                ShortcutHint(title: "Back", keys: "esc")
            }
            if let status = model.footerStatus {
                Divider().frame(height: 14)
                FooterStatusButton(action: status)
            }
            Spacer()
            if let primary = model.primaryActionTitle {
                ShortcutHint(title: primary, keys: "↵")
                Divider().frame(height: 14)
                ShortcutHint(title: "Actions", keys: "⌘K")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(WindowDragArea())
        .background(LauncherTheme.chrome)
    }
}

/// Clickable footer status, such as Quick AI's current model.
private struct FooterStatusButton: View {
    let action: LauncherAction
    @State private var isHovering = false

    var body: some View {
        Button(action: action.perform) {
            HStack(spacing: 5) {
                Image(systemName: action.symbol)
                Text(action.title).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 12))
            .foregroundStyle(isHovering ? .primary : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(isHovering ? LauncherTheme.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovering = $0 }
        .help(action.shortcut.map { "Change model (\($0))" } ?? "Change model")
    }
}

private struct ResultRow: View {
    let model: LauncherModel
    let item: SearchItem
    let alias: String?
    /// Position in `model.results`.
    let resultIndex: Int
    /// Beside a detail pane: no subtitle or kind label (the accessory still shows).
    var compact = false
    /// `⌘1`…`⌘9` shown on rows the active scope lets you activate by number.
    var quickKey: String?

    // Read here, not in the lazy parent's closure, so the row itself tracks the selection.
    private var isSelected: Bool { model.selectedIndex == model.rowIndex(ofResult: resultIndex) }
    /// Keyboard focus is in the detail pane, so the selection is drawn fainter.
    private var isDimmed: Bool { model.detailFocusIndex != nil }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.shared.icon(for: item))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 22, height: 22)
                .foregroundStyle(.primary)
            Text(item.title)
                .lineLimit(1)
            if !compact, let subtitle = item.subtitle {
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let alias {
                Text(alias)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(.quaternary))
            }
            if let accessory = item.accessory {
                Text(accessory)
                    .foregroundStyle(.secondary)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .layoutPriority(1)
            } else if !compact, quickKey == nil {
                Text(kindLabel)
                    .foregroundStyle(.secondary)
                    .font(.system(size: 12))
            }
            if let quickKey {
                Text(quickKey)
                    .foregroundStyle(.tertiary)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .fixedSize()
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? LauncherTheme.selection.opacity(isDimmed ? 0.5 : 1) : .clear)
        )
    }

    private var kindLabel: String {
        switch item.target {
        case .application: "Application"
        case .file: item.subtype == .folder ? "Folder" : "File"
        case .url:
            switch item.subtype {
            case .systemCommand: "System Settings"
            case .directSearch: item.stableKey.hasPrefix(WebResult.keyPrefix) ? "Result" : "Web Search"
            case .contact: "Contact"
            case .event: "Event"
            case .reminder: "Reminder"
            case .bookmark: "Bookmark"
            case .history: "History"
            case .openTab: "Tab"
            default: "Link"
            }
        case .command(let id):
            id.hasPrefix(ShortcutCatalog.keyPrefix) ? "Shortcut" : item.subtype == .scriptCommand ? "Script" : "Command"
        case .scope: item.subtype == .directSearch ? "Fallback" : "Command"
        }
    }
}

private struct ResultTile: View {
    let model: LauncherModel
    let item: SearchItem
    let resultIndex: Int

    private var isSelected: Bool { model.selectedIndex == model.rowIndex(ofResult: resultIndex) }

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isSelected ? LauncherTheme.selection : LauncherTheme.subtleFill)
            .overlay {
                if let glyph = item.subtitle {
                    Text(glyph).font(.system(size: 34))
                } else {
                    Image(nsImage: IconCache.shared.icon(for: item))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(14)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? LauncherTheme.accent : .clear, lineWidth: 2)
            }
            .aspectRatio(1, contentMode: .fit)
            .contentShape(Rectangle())
            .help(item.title)
    }
}

private struct CalculatorCard: View {
    let result: CalculatorResult
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 0) {
            side(value: result.input, label: result.inputLabel)
            Image(systemName: "arrow.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(.quaternary))
            side(value: result.output, label: result.outputLabel)
        }
        .frame(height: 112)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? LauncherTheme.selection : LauncherTheme.subtleFill)
        )
    }

    private func side(value: String, label: String) -> some View {
        VStack(spacing: 8) {
            Text(value)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .textSelection(.enabled)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(.quaternary))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }
}

private struct ShortcutHint: View {
    let title: String
    let keys: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.primary)
            Text(keys)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(.quaternary))
        }
        .font(.system(size: 12))
    }
}

/// Drags the launcher window from empty chrome (search bar margins, footer); the panel itself isn't
/// movable by background so clicks on results never start a drag.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }

        override var mouseDownCanMoveWindow: Bool { true }
    }
}
