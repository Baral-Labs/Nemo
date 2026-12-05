import SwiftUI

/// The ⌘K action menu for the selected result.
struct ActionPanelView: View {
    let model: LauncherModel

    private static let rowHeight: CGFloat = 30
    private static let maxVisibleRows = 11

    var body: some View {
        let actions = model.actions
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                        row(action, isSelected: index == model.actionIndex)
                            .id(index)
                            .onTapGesture {
                                model.actionIndex = index
                                model.activateSelection()
                            }
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.automatic)
            .frame(height: Self.height(for: actions.count))
            .onChange(of: model.actionIndex) { _, index in proxy.scrollTo(index) }
        }
        .frame(width: 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
    }

    private static func height(for count: Int) -> CGFloat {
        let rows = CGFloat(min(count, maxVisibleRows))
        return rows * rowHeight + max(rows - 1, 0) * 2 + 12
    }

    private func row(_ action: LauncherAction, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: action.symbol)
                .frame(width: 18)
                .foregroundStyle(.secondary)
            Text(action.title)
                .lineLimit(1)
            Spacer(minLength: 16)
            if let shortcut = action.shortcut {
                Text(shortcut)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? LauncherTheme.selection : .clear)
        )
        .contentShape(Rectangle())
    }
}
