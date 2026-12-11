import CoreGraphics
import Testing
@testable import Applets

struct AppletGridTests {
    private func widths(_ tracks: [AppletGrid.Track]) -> [Double] {
        tracks.map { track in
            switch track {
            case .points(let points): points
            case .share(let share): share
            }
        }
    }

    @Test func anAdaptiveGridFitsAsManyColumnsAsItsWidthHolds() {
        let columns = AppletGrid.Columns.adaptive(minimum: 100, maximum: nil, limit: nil)
        let wide = AppletGrid.tracks(for: columns, width: 1000, spacing: 10, count: 3)
        #expect(wide.count == 9)
        #expect(abs(widths(wide)[0] - 920.0 / 9) < 0.0001)

        let narrow = AppletGrid.tracks(for: columns, width: 350, spacing: 10, count: 3)
        #expect(widths(narrow) == [110, 110, 110])
    }

    @Test func aMaximumWidthKeepsColumnsFromSpreading() {
        let columns = AppletGrid.Columns.adaptive(minimum: 100, maximum: 105, limit: nil)
        let tracks = AppletGrid.tracks(for: columns, width: 1150, spacing: 10, count: 20)
        #expect(widths(tracks) == Array(repeating: 105, count: 10))
    }

    @Test func aColumnCountIsTheMostAnAdaptiveGridMakes() {
        let columns = AppletGrid.Columns.adaptive(minimum: 100, maximum: nil, limit: 4)
        let wide = AppletGrid.tracks(for: columns, width: 1000, spacing: 10, count: 9)
        #expect(widths(wide) == Array(repeating: 242.5, count: 4))
        #expect(AppletGrid.tracks(for: columns, width: 250, spacing: 10, count: 9).count == 2)
    }

    @Test func aGridNarrowerThanOneColumnShrinksItsOnlyColumn() {
        let columns = AppletGrid.Columns.adaptive(minimum: 100, maximum: 120, limit: nil)
        #expect(widths(AppletGrid.tracks(for: columns, width: 60, spacing: 10, count: 5)) == [60])
        #expect(widths(AppletGrid.tracks(for: columns, width: 0, spacing: 10, count: 5)) == [0])
    }

    @Test func anAdaptiveGridWithNoWidthPutsEveryCellOnOneRow() {
        let open = AppletGrid.Columns.adaptive(minimum: 100, maximum: 120, limit: nil)
        let ideal = AppletGrid.tracks(for: open, width: nil, spacing: 10, count: 5)
        #expect(widths(ideal) == Array(repeating: 120, count: 5))
        #expect(widths(AppletGrid.tracks(for: open, width: .infinity, spacing: 10, count: 0)) == [120])

        let capped = AppletGrid.Columns.adaptive(minimum: 100, maximum: nil, limit: 3)
        #expect(widths(AppletGrid.tracks(for: capped, width: nil, spacing: 10, count: 5)) == [100, 100, 100])
    }

    @Test func listedTracksDoNotFollowTheWidth() {
        let columns = AppletGrid.Columns.tracks([.points(200), .share(1)])
        #expect(AppletGrid.tracks(for: columns, width: 2000, spacing: 8, count: 10) == [.points(200), .share(1)])
    }

    @Test func aSpanOfAllCoversEveryColumnAndStartsItsOwnRow() {
        let cells = AppletGrid.cells(spans: [1, .max, 1, 1], columns: 3)
        #expect(cells == [
            AppletGrid.Cell(row: 0, column: 0, span: 1),
            AppletGrid.Cell(row: 1, column: 0, span: 3),
            AppletGrid.Cell(row: 2, column: 0, span: 1),
            AppletGrid.Cell(row: 2, column: 1, span: 1),
        ])
    }

    @Test func justifyPlacesTheRoomLeftOver() {
        #expect(AppletJustify.leading.indent(content: 300, in: 500) == 0)
        #expect(AppletJustify.center.indent(content: 300, in: 500) == 100)
        #expect(AppletJustify.trailing.indent(content: 300, in: 500) == 200)
        #expect(AppletJustify.trailing.indent(content: 600, in: 500) == 0)
        #expect(AppletJustify.center.indent(content: 300, in: nil) == 0)
    }
}
