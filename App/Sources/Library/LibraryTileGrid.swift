import SwiftUI

/// The Library's categories as tiles in columns, with no hole in the grid: the last tile is a wide one at the end, and
/// the one before it takes the place that would stay empty beside it.
struct LibraryTileGrid: Layout {
    let columns: Int
    var spacing: CGFloat = 8

    /// How many columns each of `count` tiles takes. Genres goes while the server can't be asked, so the tiles before
    /// the last one don't always fill their rows.
    static func spans(count: Int, columns: Int) -> [Int] {
        guard count > 0 else { return [] }
        let columns = max(1, columns)
        var spans = Array(repeating: 1, count: count)
        let free = columns - (count - 1) % columns
        if free == 1, columns > 1 {
            spans[count - 2] = 2
            spans[count - 1] = columns
        } else {
            spans[count - 1] = free
        }
        return spans
    }

    /// The tiles in rows, as places in the list: a tile that doesn't fit beside the ones before it starts a row.
    static func rows(count: Int, columns: Int) -> [[(tile: Int, column: Int, span: Int)]] {
        var rows: [[(tile: Int, column: Int, span: Int)]] = []
        var column = 0
        for (tile, span) in spans(count: count, columns: columns).enumerated() {
            if rows.isEmpty || column + span > max(1, columns) {
                rows.append([])
                column = 0
            }
            rows[rows.count - 1].append((tile, column, span))
            column += span
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: frames(of: subviews, width: width).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(of: subviews, width: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .init(frame.size))
        }
    }

    /// Every tile of a row is as tall as its tallest.
    private func frames(of subviews: Subviews, width: CGFloat) -> [CGRect] {
        let column = max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        var frames = subviews.map { _ in CGRect.zero }
        var y: CGFloat = 0
        for row in Self.rows(count: subviews.count, columns: columns) {
            var height: CGFloat = 0
            for place in row {
                let width = column * CGFloat(place.span) + spacing * CGFloat(place.span - 1)
                frames[place.tile] = CGRect(
                    x: (column + spacing) * CGFloat(place.column), y: y, width: width, height: 0)
                height = max(height, subviews[place.tile].sizeThatFits(.init(width: width, height: nil)).height)
            }
            for place in row { frames[place.tile].size.height = height }
            y += height + spacing
        }
        return frames
    }
}
