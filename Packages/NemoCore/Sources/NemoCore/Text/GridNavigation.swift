/// Arrow-key movement over a grid whose sections each start on a new row.
/// Indexes are flat positions across all sections, in display order.
public struct GridNavigation: Sendable, Equatable {
    public enum Direction: Sendable { case left, right, up, down }

    public let sectionCounts: [Int]
    public let columns: Int

    public init(sectionCounts: [Int], columns: Int) {
        self.sectionCounts = sectionCounts
        self.columns = max(columns, 1)
    }

    private var total: Int { sectionCounts.reduce(0, +) }

    /// Left/right step through items (crossing sections); up/down keep the column, clamped to shorter rows.
    public func move(from index: Int, _ direction: Direction) -> Int {
        guard total > 0 else { return 0 }
        let index = min(max(index, 0), total - 1)
        switch direction {
        case .left: return max(index - 1, 0)
        case .right: return min(index + 1, total - 1)
        case .up, .down: break
        }
        guard let (section, offset) = locate(index) else { return index }
        let row = offset / columns
        let column = offset % columns
        let start = sectionStart(section)
        let count = sectionCounts[section]
        let lastRow = (count - 1) / columns

        if direction == .up {
            if row > 0 { return start + (row - 1) * columns + column }
            guard let previous = (0..<section).last(where: { sectionCounts[$0] > 0 }) else { return index }
            let previousCount = sectionCounts[previous]
            let rowStart = ((previousCount - 1) / columns) * columns
            return sectionStart(previous) + min(rowStart + column, previousCount - 1)
        }
        if row < lastRow { return start + min((row + 1) * columns + column, count - 1) }
        guard let next = (section + 1..<sectionCounts.count).first(where: { sectionCounts[$0] > 0 }) else { return index }
        return sectionStart(next) + min(column, sectionCounts[next] - 1)
    }

    private func sectionStart(_ section: Int) -> Int {
        sectionCounts.prefix(section).reduce(0, +)
    }

    private func locate(_ index: Int) -> (section: Int, offset: Int)? {
        var start = 0
        for (section, count) in sectionCounts.enumerated() {
            if index < start + count { return (section, index - start) }
            start += count
        }
        return nil
    }
}
