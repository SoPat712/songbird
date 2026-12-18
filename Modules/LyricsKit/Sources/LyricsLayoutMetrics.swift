import Foundation

/// Width constraints shared by lyric measurement and placement.
public enum LyricsLayoutMetrics {
    /// Headroom for transient word and held-letter growth.
    public static let maximumTextScale: CGFloat = 1.08

    /// The visible lyric column after removing its horizontal padding.
    public static func columnWidth(viewportWidth: CGFloat, leadingPadding: CGFloat, trailingPadding: CGFloat) -> CGFloat
    {
        max(0, viewportWidth - leadingPadding - trailingPadding)
    }

    /// Bounds every measurement, including ideal-size queries, to the visible column.
    public static func lineWidth(proposedWidth: CGFloat?, columnWidth: CGFloat) -> CGFloat {
        let availableWidth = max(0, columnWidth)
        guard let proposedWidth, proposedWidth.isFinite else { return availableWidth }
        return min(availableWidth, max(0, proposedWidth))
    }

    /// The current-size text width, reserving the largest swell plus four percent of headroom.
    /// The glow may spill into the side padding; only the glyphs must stay on screen.
    public static func wrappingWidth(columnWidth: CGFloat, maximumScale: CGFloat = maximumTextScale) -> CGFloat {
        let scale = maximumScale.isFinite ? max(maximumTextScale, maximumScale) : maximumTextScale
        return max(0, columnWidth) * 0.96 / scale
    }
}
