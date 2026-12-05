import Testing
@testable import NemoCore

struct GridNavigationTests {
    // Section A: 10 items (rows of 4: 0-3, 4-7, 8-9); section B: 3 items (10-12).
    let grid = GridNavigation(sectionCounts: [10, 3], columns: 4)

    @Test func leftRightStepAcrossSections() {
        #expect(grid.move(from: 9, .right) == 10)
        #expect(grid.move(from: 10, .left) == 9)
        #expect(grid.move(from: 0, .left) == 0)
        #expect(grid.move(from: 12, .right) == 12)
    }

    @Test func upDownKeepColumnWithinSection() {
        #expect(grid.move(from: 1, .down) == 5)
        #expect(grid.move(from: 5, .up) == 1)
        #expect(grid.move(from: 1, .up) == 1)
    }

    @Test func downClampsToShortLastRow() {
        #expect(grid.move(from: 7, .down) == 9)
    }

    @Test func downFromLastRowEntersNextSectionAtSameColumn() {
        #expect(grid.move(from: 9, .down) == 11)
        #expect(grid.move(from: 3, .down) == 7)
        #expect(grid.move(from: 12, .down) == 12)
    }

    @Test func upFromFirstRowEntersPreviousSectionLastRow() {
        #expect(grid.move(from: 11, .up) == 9)
        #expect(grid.move(from: 10, .up) == 8)
        #expect(grid.move(from: 12, .up) == 9)
    }

    @Test func skipsEmptySections() {
        let sparse = GridNavigation(sectionCounts: [2, 0, 2], columns: 4)
        #expect(sparse.move(from: 1, .down) == 3)
        #expect(sparse.move(from: 2, .up) == 0)
    }

    @Test func emptyGridStaysAtZero() {
        #expect(GridNavigation(sectionCounts: [], columns: 8).move(from: 3, .down) == 0)
    }
}
