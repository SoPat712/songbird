import Foundation
import LyricsKit
import Testing

struct LyricsLayoutMetricsTests {
    @Test func phoneWrapWidthSubtractsBothPaddingsBeforeReservingScaleHeadroom() {
        let columnWidth = LyricsLayoutMetrics.columnWidth(viewportWidth: 402, leadingPadding: 24, trailingPadding: 22)
        let wrappingWidth = LyricsLayoutMetrics.wrappingWidth(columnWidth: columnWidth)

        #expect(columnWidth == 356)
        #expect(abs(wrappingWidth - 356 * 0.96 / 1.08) < 1e-9)
        #expect(24 + wrappingWidth * 1.08 < 380)
    }

    @Test(arguments: [CGFloat(320), 375, 390, 402, 430, 554, 768])
    func scaledTextFitsFromEitherAlignedEdge(viewportWidth: CGFloat) {
        let columnWidth = LyricsLayoutMetrics.columnWidth(
            viewportWidth: viewportWidth, leadingPadding: 24, trailingPadding: 22)
        let wrappingWidth = LyricsLayoutMetrics.wrappingWidth(columnWidth: columnWidth)

        for scale in [CGFloat(0.96), 1, 1.025, 1.08] {
            let drawnWidth = wrappingWidth * scale
            let leadingAlignedEnd = 24 + drawnWidth
            let trailingAlignedStart = viewportWidth - 22 - drawnWidth
            #expect(leadingAlignedEnd <= viewportWidth - 22 + 1e-9)
            #expect(trailingAlignedStart >= 24 - 1e-9)
        }
    }

    @Test func tabletWrapWidthUsesTheUnpaddedColumn() {
        let columnWidth = LyricsLayoutMetrics.columnWidth(viewportWidth: 554, leadingPadding: 0, trailingPadding: 0)
        let wrappingWidth = LyricsLayoutMetrics.wrappingWidth(columnWidth: columnWidth)

        #expect(columnWidth == 554)
        #expect(wrappingWidth * 1.08 < 554)
    }

    @Test(arguments: [CGFloat(0.9), 1, 1.08, 1.25, 2, 4])
    func fontStyleScalingCannotOutgrowTheWidthBudget(scale: CGFloat) {
        let columnWidth: CGFloat = 356
        let wrappingWidth = LyricsLayoutMetrics.wrappingWidth(columnWidth: columnWidth, maximumScale: scale)

        #expect(wrappingWidth * scale <= columnWidth)
    }

    @Test(arguments: [CGFloat(0), 20, 46])
    func collapsedViewportNeverProducesNegativeWidths(viewportWidth: CGFloat) {
        let columnWidth = LyricsLayoutMetrics.columnWidth(
            viewportWidth: viewportWidth, leadingPadding: 24, trailingPadding: 22)
        let wrappingWidth = LyricsLayoutMetrics.wrappingWidth(columnWidth: columnWidth)

        #expect(columnWidth == 0)
        #expect(wrappingWidth == 0)
    }

    @Test func idealAndUnboundedProposalsUseTheVisibleColumn() {
        for proposal in [CGFloat?.none, .some(.infinity), .some(.nan), .some(900)] {
            let width = LyricsLayoutMetrics.lineWidth(proposedWidth: proposal, columnWidth: 356)
            #expect(width == 356)
        }
    }

    @Test func narrowerProposalsStayWithinTheVisibleColumn() {
        #expect(LyricsLayoutMetrics.lineWidth(proposedWidth: 274, columnWidth: 356) == 274)
        #expect(LyricsLayoutMetrics.lineWidth(proposedWidth: -1, columnWidth: 356) == 0)
        #expect(LyricsLayoutMetrics.lineWidth(proposedWidth: nil, columnWidth: 0) == 0)
    }
}
