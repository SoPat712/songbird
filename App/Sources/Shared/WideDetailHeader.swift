import DesignSystem
import SwiftUI

extension EnvironmentValues {
    /// The page about one album, playlist or mix has its cover, facts and buttons in a column of their own beside the
    /// songs. The largest text needs the page's whole width instead.
    var showsSideColumn: Bool {
        widePage?.isSideways == true && !dynamicTypeSize.isAccessibilitySize
    }
}

/// The colors of what stands on a cover's own color.
struct CoverTint {
    let background: Color
    let primary: Color
    let secondary: Color
    let colorScheme: ColorScheme

    init(_ palette: ArtworkPalette?, contrast: ColorSchemeContrast = .standard) {
        background = palette?.background ?? Color(.darkGray)
        primary = palette?.primaryText ?? .white
        secondary = contrast == .increased ? primary : palette?.secondaryText ?? .white.opacity(0.85)
        colorScheme = palette?.isDark == false ? .light : .dark
    }
}

/// A page about one album, playlist or mix. On its side a tablet has two columns: what the page is about, which
/// stays, and the songs, which scroll. Elsewhere there is only `content`, which then starts with the header itself.
struct WideDetailColumns<Side: View, Content: View>: View {
    let tint: Color
    @ViewBuilder let side: Side
    @ViewBuilder let content: Content
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn

    var body: some View {
        if let widePage {
            HStack(spacing: 0) {
                if showsSideColumn {
                    // It scrolls only where a low window can't hold it all.
                    ScrollView { side }
                        .scrollBounceBehavior(.basedOnSize)
                        .scrollIndicators(.hidden)
                        .frame(width: widePage.sideColumnWidth)
                        // Under the bars and out to the window's edge.
                        .background(tint, ignoresSafeAreaEdges: .all)
                }
                content
                    .songRowWidth(showsSideColumn ? widePage.sideListWidth : nil)
            }
        } else {
            content
        }
    }
}

/// The cover, title, facts and buttons of an album, a playlist or a mix on a wide page, on the cover's color: under
/// each other in the column beside the songs, or, on an upright page, the cover at the left and the rest beside it,
/// ending at the same height.
struct WideDetailHeader<Artwork: View, Details: View, Actions: View>: View {
    let tint: Color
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
                    : AnyLayout(HStackLayout(alignment: .bottom, spacing: page.margin))
                layout {
                    cover(page.headerCoverSize)
                    VStack(alignment: .leading, spacing: 20) {
                        details
                        // As wide as on a phone: stretched over the page, two buttons were most of what it showed.
                        actions
                            .frame(maxWidth: 420, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, page.margin)
        .padding(.top, 12)
        .padding(.bottom, 24)
        // Scroll content has no safe area to ignore, so the color reaches upward itself, behind the bars and into
        // any pull past the top.
        .background(alignment: .bottom) { tint.padding(.top, -1000) }
    }

    private func cover(_ side: CGFloat) -> some View {
        artwork
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.25), radius: 17, y: 12)
            .accessibilityHidden(true)
    }
}
