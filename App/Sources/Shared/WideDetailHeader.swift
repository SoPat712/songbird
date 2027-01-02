import DesignSystem
import SwiftUI
import UIKit

extension EnvironmentValues {
    /// The page about one album, playlist or mix has its cover, facts and buttons in a column of their own beside the
    /// songs. The largest text needs the page's whole width instead.
    var showsSideColumn: Bool {
        widePage?.isSideways == true && !dynamicTypeSize.isAccessibilitySize && !hasHeaderAcross
    }

    /// The page keeps its header above the rest however wide it is: an artist's shelves need the whole width.
    @Entry var hasHeaderAcross = false
}

extension WidePage {
    /// The cover at the left of a header above the songs. A page beside the open sidebar is about as wide as it is
    /// tall, and a cover sized by its width alone left the songs little more than half of it.
    var detailCoverSize: CGFloat { min(headerCoverSize, max(200, height * 0.26)).rounded() }
}

/// A flat color made from a cover's, washed out so that it stays quiet (`CoverWash`), and what is written on it, black in
/// light mode and white in dark mode.
struct CoverTint {
    /// How strong the quiet lines are, as a share of the title's color.
    private static let quiet = 0.7

    let background: Color
    let primary = Color.primary
    let secondary: Color

    init(_ palette: ArtworkPalette?, contrast: ColorSchemeContrast = .standard) {
        secondary = contrast == .increased ? .primary : .primary.opacity(Self.quiet)
        guard let palette else {
            // No cover, or one that hasn't been looked at yet.
            background = Color(.secondarySystemBackground)
            return
        }
        let cover = palette.background.resolve(in: EnvironmentValues())
        let washes = [false, true].map { isDark in
            let wash = CoverWash(
                red: Double(cover.red), green: Double(cover.green), blue: Double(cover.blue), isDark: isDark)
            return UIColor(red: wash.red, green: wash.green, blue: wash.blue, alpha: 1)
        }
        background = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? washes[1] : washes[0] })
    }
}

/// A page about one album, playlist or mix. On its side a tablet has two columns: what the page is about, which
/// stays, and the songs, which scroll. Elsewhere there is only `content`, which then starts with the header itself.
struct WideDetailColumns<Side: View, Content: View>: View {
    @ViewBuilder let side: Side
    @ViewBuilder let content: Content
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    /// Turned, the page moves its header from above the songs into the column, or back.
    @State private var ground = ArtworkGroundSlot()

    var body: some View {
        columns.environment(\.artworkGroundSlot, ground)
    }

    @ViewBuilder private var columns: some View {
        if let widePage {
            HStack(spacing: 0) {
                if showsSideColumn {
                    // It scrolls only where a low window can't hold it all.
                    ScrollView { side.keepsWidePage(widePage) }
                        .scrollBounceBehavior(.basedOnSize)
                        .scrollIndicators(.hidden)
                        // The colors behind it end softly beside it, under the songs, and not at its edge.
                        .scrollClipDisabled()
                        .frame(width: widePage.sideColumnWidth)
                }
                content
                    .songRowWidth(showsSideColumn ? widePage.sideListWidth : nil)
            }
            .dissolves(between: showsSideColumn)
        } else {
            content
        }
    }
}

/// The name of an album, a playlist or a mix in that header. A long one is set smaller, so that the facts and the buttons
/// under it stay in view.
struct WideDetailTitle: View {
    let title: String
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var font: Font {
        let isLong = title.count > 36
        if showsSideColumn { return isLong ? .title2 : .title }
        return isLong ? .title : .largeTitle
    }

    var body: some View {
        Text(title)
            .font(font.weight(.heavy))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 4)
            // While the sidebar moves, the title breaks into its new lines at once. They slid over each other on the way.
            .transaction(value: widePage?.contentWidth) { $0.animation = nil }
            .geometryGroup()
    }
}

/// `DetailHeader` on a wide page: under each other in the column beside the songs, or, on an upright page, the cover at
/// the left and the rest beside it, ending at the same height where the rest isn't taller.
struct WideDetailHeader<Artwork: View, Details: View, Actions: View>: View {
    @ViewBuilder let artwork: Artwork
    @ViewBuilder let details: Details
    @ViewBuilder let actions: Actions
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let page = widePage ?? .standard
        Group {
            if showsSideColumn {
                VStack(alignment: .leading, spacing: 20) {
                    cover(page.sideCoverSize)
                    details
                    actions
                }
            } else {
                let layout =
                    dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: page.margin))
                layout {
                    cover(page.detailCoverSize)
                    VStack(alignment: .leading, spacing: 20) {
                        details
                        actions
                    }
                    // Words taller than the cover end below it: on every page the cover stands at the same height.
                    .frame(
                        maxWidth: .infinity,
                        minHeight: dynamicTypeSize.isAccessibilitySize ? nil : page.detailCoverSize,
                        alignment: .bottomLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, page.margin)
        .padding(.top, 12)
        .padding(.bottom, 24)
    }

    private func cover(_ side: CGFloat) -> some View { artwork.frame(width: side, height: side) }
}
